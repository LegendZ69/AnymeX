package com.anymex.desktop.util
import com.googlecode.d2j.node.DexFileNode
import com.googlecode.d2j.node.insn.MethodStmtNode
import com.googlecode.d2j.node.insn.Stmt2RNode
import com.googlecode.d2j.node.insn.TypeStmtNode
import com.googlecode.d2j.reader.MultiDexFileReader
import com.googlecode.d2j.reader.Op
import org.objectweb.asm.Opcodes
import java.nio.file.Files
import java.nio.file.Path

/**
 * Per-method construction oracle extracted directly from the uncorrupted DEX.
 *
 * - [initCalls]: ordered list of `(owner, desc)` for every non-delegating
 *   `INVOKE_DIRECT[_RANGE] <init>` in the DEX method. Because DEX evaluates
 *   constructor arguments between `NEW_INSTANCE` and `INVOKE_DIRECT <init>`,
 *   `INVOKE_DIRECT <init>` appears in the exact post-argument order that
 *   dex2jar emits JVM `NEW` + `INVOKESPECIAL <init>` pairs, AND carries the
 *   exact constructor descriptor — preventing sibling Filter subclasses with
 *   identical superclasses from being shifted or swapped.
 * - [newInstances]: ordered list of `NEW_INSTANCE` target types as a fallback
 *   when [initCalls] doesn't match.
 */
data class DexMethodConstructions(
    val initCalls: List<Pair<String, String>>,
    val newInstances: List<String>,
)

object DexNewInstanceOracle {

    private fun stripDescriptor(typeDescriptor: String): String =
        typeDescriptor.removePrefix("L").removeSuffix(";")

    private fun computeThisRegister(
        totalRegister: Int,
        access: Int,
        parameterTypes: Array<String>?,
    ): Int? {
        if ((access and Opcodes.ACC_STATIC) != 0) return null
        var paramRegs = 1 // `this`
        if (parameterTypes != null) {
            for (pt in parameterTypes) {
                paramRegs += if (pt == "J" || pt == "D") 2 else 1
            }
        }
        val reg = totalRegister - paramRegs
        return if (reg >= 0) reg else null
    }

    /**
     * Key format matches what BytecodeEditor already needs at the call site:
     * "<ownerInternalName>#<methodName>#<methodDesc>", e.g.
     * "eu/kanade/tachiyomi/extension/en/mangadistrict/ExtensionGenerated#<init>#()V"
     */
    fun loadConstructions(dexFile: Path, jarLabel: String): Map<String, DexMethodConstructions> {
        val result = LinkedHashMap<String, DexMethodConstructions>()
        try {
            val reader = MultiDexFileReader.open(Files.readAllBytes(dexFile))
            val fileNode = DexFileNode()
            reader.accept(fileNode)

            for (classNode in fileNode.clzs) {
                val classInternal = stripDescriptor(classNode.className)
                val superInternal = classNode.superClass?.let(::stripDescriptor)
                val methods = classNode.methods ?: continue
                for (methodNode in methods) {
                    val code = methodNode.codeNode ?: continue
                    val key = "$classInternal#${methodNode.method.name}#${methodNode.method.desc}"
                    val existing = result[key]
                    val initCalls = existing?.initCalls?.toMutableList() ?: mutableListOf()
                    val newInstances = existing?.newInstances?.toMutableList() ?: mutableListOf()

                    val isCtor = methodNode.method.name == "<init>"
                    val thisReg = if (isCtor) {
                        computeThisRegister(code.totalRegister, methodNode.access, methodNode.method.parameterTypes)
                    } else {
                        null
                    }
                    var skippedDelegatingCall = false
                    // Track the concrete type allocated into each register by NEW_INSTANCE
                    // (and propagated across MOVE_OBJECT). R8 frequently inlines trivial
                    // subclass constructors (e.g. Filter$Group / Filter$Select / Filter$Text
                    // subclasses) into calling the superclass's `<init>` directly on the
                    // `NEW_INSTANCE` register; resolving `receiverReg` through this map
                    // recovers the exact concrete subclass at the post-argument `<init>`
                    // site in exact JVM order.
                    val regToNewType = HashMap<Int, String>()

                    for (stmt in code.stmts) {
                        when {
                            stmt is TypeStmtNode && stmt.op == Op.NEW_INSTANCE -> {
                                val concreteType = stripDescriptor(stmt.type)
                                newInstances += concreteType
                                regToNewType[stmt.a] = concreteType
                            }
                            stmt is Stmt2RNode && (
                                stmt.op == Op.MOVE_OBJECT ||
                                    stmt.op == Op.MOVE_OBJECT_FROM16 ||
                                    stmt.op == Op.MOVE_OBJECT_16
                                ) -> {
                                val moved = regToNewType[stmt.b]
                                if (moved != null) {
                                    regToNewType[stmt.a] = moved
                                } else {
                                    regToNewType.remove(stmt.a)
                                }
                            }
                            stmt is MethodStmtNode &&
                                (stmt.op == Op.INVOKE_DIRECT || stmt.op == Op.INVOKE_DIRECT_RANGE) &&
                                stmt.method.name == "<init>" -> {
                                val owner = stripDescriptor(stmt.method.owner)
                                val receiverReg = stmt.args?.firstOrNull()
                                if (isCtor &&
                                    !skippedDelegatingCall &&
                                    thisReg != null &&
                                    receiverReg == thisReg &&
                                    (owner == classInternal || owner == superInternal)
                                ) {
                                    skippedDelegatingCall = true
                                    continue
                                }
                                val concreteOwner = receiverReg?.let { regToNewType.remove(it) } ?: owner
                                initCalls += (concreteOwner to stmt.method.desc)
                            }
                        }
                    }

                    result[key] = DexMethodConstructions(
                        initCalls = initCalls,
                        newInstances = newInstances,
                    )
                }
            }
        } catch (e: Throwable) {
            Logger.log(
                "[$jarLabel] Failed to load DEX oracle from $dexFile: ${e.javaClass.simpleName}: ${e.message} " +
                        "— proceeding without it, ambiguous constructions will be left unrepaired",
                LogLevel.ERROR,
            )
        }
        return result
    }

    /** Backwards-compatible wrapper returning raw NEW_INSTANCE type lists. */
    fun load(dexFile: Path, jarLabel: String): Map<String, List<String>> =
        loadConstructions(dexFile, jarLabel).mapValues { it.value.newInstances }
}