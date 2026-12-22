package com.anymex.desktop.util
import org.objectweb.asm.ClassReader
import org.objectweb.asm.ClassWriter
import org.objectweb.asm.Opcodes
import org.objectweb.asm.Type
import org.objectweb.asm.commons.ClassRemapper
import org.objectweb.asm.commons.SimpleRemapper
import org.objectweb.asm.tree.AbstractInsnNode
import org.objectweb.asm.tree.ClassNode
import org.objectweb.asm.tree.FieldInsnNode
import org.objectweb.asm.tree.InsnList
import org.objectweb.asm.tree.InsnNode
import org.objectweb.asm.tree.MethodInsnNode
import org.objectweb.asm.tree.MethodNode
import org.objectweb.asm.tree.TypeInsnNode
import org.objectweb.asm.tree.VarInsnNode
import org.objectweb.asm.tree.analysis.Analyzer
import org.objectweb.asm.tree.analysis.Frame
import org.objectweb.asm.tree.analysis.SourceInterpreter
import org.objectweb.asm.tree.analysis.SourceValue
import org.objectweb.asm.util.CheckClassAdapter
import java.io.PrintWriter
import java.io.StringWriter
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/**
 * Repairs invalid JVM bytecode produced by dex2jar when converting Aniyomi
 * extension APKs to JARs for desktop.
 *
 * Four independent dex2jar defect classes are handled:
 *
 * 1. Malformed object construction: `NEW <type-a>` / `INVOKESPECIAL
 *    <type-b>.<init>` where type-a and type-b disagree, or either
 *    disagrees with how the constructed value is actually consumed
 *    afterward. Neither NEW nor INVOKESPECIAL is trusted a priori — both
 *    are pooled as evidence alongside every consumer's required type, and
 *    the most specific type consistent with ALL of them (if one exists)
 *    is treated as correct. When jar-side evidence alone can only narrow
 *    to an abstract/interface placeholder (common for Function0/Function1
 *    lambda implementers and for Tachiyomi's Filter.Group/Filter.Select
 *    subclasses, where every candidate satisfies the same usage
 *    constraints identically), a DEX oracle (see `DexNewInstanceOracle`)
 *    supplies the concrete implementer dex2jar originally meant.
 *
 *    Disambiguation against the oracle happens in two stages:
 *      a) Sequence alignment (see `alignDexTypesForMethod`) across the
 *         WHOLE method at once: sites already resolved directly from
 *         jar-side evidence serve as fixed anchors, and every ambiguous
 *         site is aligned relative to those anchors via a longest-common-
 *         subsequence DP. This is what actually survives dex2jar's
 *         `topoLogicalSort()` reordering whole basic blocks — it doesn't
 *         depend on absolute NEW ordinal position matching, only on
 *         block-internal order being preserved (which it is).
 *      b) A per-site fallback (`resolveDexCandidate`) — first raw
 *         positional-ordinal lookup, then "unique candidate anywhere in
 *         the method's dex NEW list" — used only when alignment didn't
 *         produce an answer for that specific site (e.g. no dex data, or
 *         genuinely no anchors nearby to disambiguate against).
 *
 * 2. Corrupted super()/this() delegation calls: `ALOAD_0` (the `this`
 *    reference) immediately consumed by `INVOKESPECIAL <init>` inside a
 *    constructor, where the declared owner is neither the class itself
 *    nor its superclass. Per the JVM spec this call can only legally
 *    target one of those two — so any other owner is provably corrupted,
 *    not merely suspected, and the fix is deterministic.
 *
 * 3. Missing/incorrect StackMapTable frames. Fixed by COMPUTE_FRAMES. If
 *    a class has ONLY this defect, a frames-only recompute of the
 *    pristine original bytes is enough on its own. If a class has both
 *    this and a construction defect, that fallback is a no-op — the
 *    construction defect must be fully resolved for the class to verify.
 *
 * 4. Undersized declared maxStack on some methods — doesn't trip the JVM
 *    verifier directly, but makes ASM's `Analyzer` throw "Insufficient
 *    maximum stack size" and skip the whole method's dataflow analysis.
 *    Safe to over-estimate before analysis since Pass E recomputes the
 *    real value via COMPUTE_MAXS before writing.
 *
 * DIAGNOSTICS: every log line emitted while processing a jar is prefixed
 * with that jar's filename ([jarLabel]), since multiple jars are
 * processed concurrently elsewhere in the pipeline.
 */
object BytecodeEditor {

    fun fixAndroidClasses(jarFile: Path, dexFile: Path? = null) {
        val jarLabel = jarFile.fileName?.toString() ?: jarFile.toString()
        Logger.log("[$jarLabel] BytecodeEditor starting", LogLevel.INFO)

        val dexConstructions: Map<String, DexMethodConstructions> =
            dexFile?.let { DexNewInstanceOracle.loadConstructions(it, jarLabel) } ?: emptyMap()

        // Read every entry into memory, rewrite in place, then write a fresh
        // jar and swap it in with one atomic move. The desktop loaders run
        // concurrently (the sidecar fans requests out, the app polls), and the
        // old in-place `FileSystems.newFileSystem` mutation left the jar
        // half-formed for a racing reader — `URLClassLoader` then failed with
        // `ClassNotFoundException` on the source class. Same shape as
        // M-Extension-Server's `fixAndroidClasses`.
        val entries = readJarEntries(jarFile)
        if (entries.isEmpty()) {
            Logger.log("[$jarLabel] jar had no readable entries — nothing to do", LogLevel.ERROR)
            return
        }

        val classEntries: List<Pair<String, ByteArray>> = entries
            .filterNot { it.isDirectory }
            .mapNotNull { e -> getClassBytes(e.name, e.bytes)?.let { e.name to it } }

        val binaryNameToBytes: Map<String, ByteArray> =
            classEntries.associate { (entryName, bytes) -> entryNameToBinaryName(entryName) to bytes }
        val loader = SnapshotClassLoader(
            binaryNameToBytes,
            Thread.currentThread().contextClassLoader ?: this::class.java.classLoader,
        )

        val classNodes = LinkedHashMap<String, ClassNode>()
        val entryNameByClass = HashMap<String, String>()
        val originalBytesByName = HashMap<String, ByteArray>()
        for ((entryName, bytes) in classEntries) {
            try {
                val cn = ClassNode(Opcodes.ASM9)
                ClassReader(bytes).accept(cn, ClassReader.EXPAND_FRAMES)
                classNodes[cn.name] = cn
                entryNameByClass[cn.name] = entryName
                originalBytesByName[cn.name] = bytes
            } catch (e: Throwable) {
                Logger.log(
                    "[$jarLabel] Failed to parse $entryName: ${e.javaClass.simpleName}: ${e.message}",
                    LogLevel.ERROR,
                )
            }
        }
        Logger.log("[$jarLabel] Parsed ${classNodes.size} classes", LogLevel.INFO)

        for (cn in classNodes.values) {
            rewriteReplacedReferences(cn)
        }

        for (cn in classNodes.values) {
            fixSelfInstantiatingSingletons(cn, jarLabel)
        }

        for (cn in classNodes.values) {
            adoptPluginRequests(cn, jarLabel)
        }

        val runtimeLoader = loader.parent
        val resolved = HashMap<String, Boolean>()
        for (cn in classNodes.values) {
            skipMissingUiCalls(cn, classNodes.keys, runtimeLoader, resolved, jarLabel)
        }

        fixInterfaceMethodRefs(classNodes, runtimeLoader, jarLabel)

        val constructorsNeeded = LinkedHashSet<Pair<String, String>>() // (owner, desc)
        for (cn in classNodes.values) {
            repairMalformedConstructions(cn, classNodes, loader, constructorsNeeded, jarLabel, dexConstructions)
        }

        clearErroneousAbstractFlags(classNodes, jarLabel)

        val ctorQueue = ArrayDeque(constructorsNeeded)
        val processedCtors = HashSet<Pair<String, String>>()
        while (ctorQueue.isNotEmpty()) {
            val item = ctorQueue.removeFirst()
            if (!processedCtors.add(item)) continue
            val (owner, desc) = item
            val target = classNodes[owner]
            if (target == null) {
                Logger.log(
                    "[$jarLabel] Constructor needed for missing class $owner$desc, skipping",
                    LogLevel.ERROR,
                )
                continue
            }
            val superName = target.superName ?: "java/lang/Object"
            ensureConstructor(target, desc, superName, jarLabel)
            if (classNodes.containsKey(superName)) {
                ctorQueue.addLast(superName to desc)
            }
        }

        // entry name -> rewritten bytes (absent = keep the original entry bytes)
        val rewritten = HashMap<String, ByteArray>()
        for ((name, cn) in classNodes) {
            val entryName = entryNameByClass[name] ?: continue

            val attempt1Bytes = try {
                val cw = ClassWriterWithLoader(ClassWriter.COMPUTE_FRAMES or ClassWriter.COMPUTE_MAXS, loader)
                cn.accept(cw)
                cw.toByteArray()
            } catch (e: Throwable) {
                Logger.log(
                    "[$jarLabel] Frame computation threw for $name: ${e.javaClass.simpleName}: ${e.message}",
                    LogLevel.ERROR,
                )
                null
            }

            val attempt1Problems = attempt1Bytes?.let { verify(it, loader) }
            if (attempt1Bytes != null && attempt1Problems == null) {
                rewritten[entryName] = attempt1Bytes
                continue
            }
            if (attempt1Bytes != null) {
                Logger.log(
                    "[$jarLabel] Pattern-repaired $name still fails verification, " +
                            "falling back to frame-only recompute of the original class:\n$attempt1Problems",
                    LogLevel.ERROR,
                )
            }

            val originalBytes = originalBytesByName[name]
            val framesOnly = originalBytes?.let { bytes ->
                try {
                    val freshNode = ClassNode(Opcodes.ASM9)
                    ClassReader(remapReplaced(bytes)).accept(freshNode, ClassReader.EXPAND_FRAMES)
                    recomputeFramesAndVerify(freshNode, loader, jarLabel)
                } catch (e: Throwable) {
                    Logger.log(
                        "[$jarLabel] Failed to re-parse original bytes for $name: ${e.javaClass.simpleName}: ${e.message}",
                        LogLevel.ERROR,
                    )
                    null
                }
            }

            if (framesOnly != null) {
                rewritten[entryName] = framesOnly
                continue
            }

            Logger.log(
                "[$jarLabel] Frame-only recompute also failed for $name; this class likely still has an " +
                        "unresolved malformed-construction site — keeping untouched original bytes",
                LogLevel.ERROR,
            )
            originalBytes?.let { bytes -> runCatching { remapReplaced(bytes) }.getOrNull() }
                ?.let { rewritten[entryName] = it }
        }

        writeJarAtomically(jarFile, entries, rewritten, jarLabel)

        Logger.log("[$jarLabel] BytecodeEditor finished", LogLevel.INFO)
    }

    // ---------------------------------------------------------------------
    // Setup helpers
    // ---------------------------------------------------------------------

    private data class JarEntryData(
        val name: String,
        val bytes: ByteArray,
        val isDirectory: Boolean,
    )

    private fun readJarEntries(jarFile: Path): List<JarEntryData> {
        val out = ArrayList<JarEntryData>()
        try {
            ZipInputStream(Files.newInputStream(jarFile).buffered()).use { input ->
                while (true) {
                    val entry = input.nextEntry ?: break
                    out += JarEntryData(
                        name = entry.name,
                        bytes = if (entry.isDirectory) ByteArray(0) else input.readBytes(),
                        isDirectory = entry.isDirectory,
                    )
                    input.closeEntry()
                }
            }
        } catch (e: Throwable) {
            Logger.log(
                "[${jarFile.fileName}] Failed to read jar: ${e.javaClass.simpleName}: ${e.message}",
                LogLevel.ERROR,
            )
        }
        return out
    }

    private fun writeJarAtomically(
        jarFile: Path,
        entries: List<JarEntryData>,
        rewritten: Map<String, ByteArray>,
        jarLabel: String,
    ) {
        val parent = jarFile.parent ?: java.nio.file.Paths.get("")
        val tmp = Files.createTempFile(parent, "dartotsu-bce-", ".jar")
        try {
            ZipOutputStream(Files.newOutputStream(tmp).buffered()).use { out ->
                val seen = HashSet<String>()
                for (e in entries) {
                    if (!seen.add(e.name)) continue // drop duplicate central-dir entries
                    out.putNextEntry(ZipEntry(e.name))
                    if (!e.isDirectory) out.write(rewritten[e.name] ?: e.bytes)
                    out.closeEntry()
                }
            }
            Files.move(tmp, jarFile, StandardCopyOption.REPLACE_EXISTING)
        } catch (e: Throwable) {
            Logger.log(
                "[$jarLabel] Failed to write rewritten jar: ${e.javaClass.simpleName}: ${e.message} — " +
                        "leaving the pre-rewrite jar in place",
                LogLevel.ERROR,
            )
        } finally {
            Files.deleteIfExists(tmp)
        }
    }

    private fun entryNameToBinaryName(entryName: String): String =
        entryName.removePrefix("/").removeSuffix(".class").replace('/', '.')

    private class SnapshotClassLoader(
        private val classes: Map<String, ByteArray>,
        parent: ClassLoader,
    ) : ClassLoader(parent) {
        override fun findClass(name: String): Class<*> {
            val bytes = classes[name] ?: throw ClassNotFoundException(name)
            return defineClass(name, bytes, 0, bytes.size)
        }
    }

    private fun getClassBytes(name: String, bytes: ByteArray): ByteArray? {
        if (!name.endsWith(".class") || bytes.size < 4) return null
        val magicOk = bytes[0] == 0xCA.toByte() && bytes[1] == 0xFE.toByte() &&
                bytes[2] == 0xBA.toByte() && bytes[3] == 0xBE.toByte()
        return if (magicOk) bytes else null
    }

    private class ClassWriterWithLoader(
        flags: Int,
        private val loader: ClassLoader,
    ) : ClassWriter(flags) {
        override fun getCommonSuperClass(type1: String, type2: String): String {
            return try {
                val c1 = Class.forName(type1.replace('/', '.'), false, loader)
                val c2 = Class.forName(type2.replace('/', '.'), false, loader)
                when {
                    c1.isAssignableFrom(c2) -> type1
                    c2.isAssignableFrom(c1) -> type2
                    c1.isInterface || c2.isInterface -> "java/lang/Object"
                    else -> {
                        var x = c1
                        while (!x.isAssignableFrom(c2)) {
                            x = x.superclass
                        }
                        x.name.replace('.', '/')
                    }
                }
            } catch (_: Throwable) {
                "java/lang/Object"
            }
        }
    }

    private fun recomputeFramesAndVerify(cn: ClassNode, loader: ClassLoader, jarLabel: String): ByteArray? {
        return try {
            val cw = ClassWriterWithLoader(ClassWriter.COMPUTE_FRAMES or ClassWriter.COMPUTE_MAXS, loader)
            cn.accept(cw)
            val bytes = cw.toByteArray()
            if (verify(bytes, loader) != null) null else bytes
        } catch (e: Throwable) {
            Logger.log("[$jarLabel] Frame-only recompute failed: ${e.javaClass.simpleName}: ${e.message}", LogLevel.ERROR)
            null
        }
    }

    private val missingClass = Regex("(?:ClassNotFoundException: |NoClassDefFoundError: )([\\w./$]+)")

    private val analyzerFailure = Regex("AnalyzerException")
    private val analyzerMissingClass =
        Regex("AnalyzerException: [^\\n]*(?:ClassNotFoundException|NoClassDefFoundError)")

    private fun blamesMissingDependency(problems: String): Boolean =
        missingClass.containsMatchIn(problems) &&
            !problems.contains("VerifyError") &&
            analyzerFailure.findAll(problems).count() == analyzerMissingClass.findAll(problems).count()

    private fun verify(bytes: ByteArray, loader: ClassLoader): String? {
        val sw = StringWriter()
        val asmProblems = try {
            CheckClassAdapter.verify(ClassReader(bytes), loader, false, PrintWriter(sw))
            sw.toString().takeIf { it.isNotBlank() }
        } catch (e: Throwable) {
            "${e.javaClass.simpleName}: ${e.message}"
        }
        if (asmProblems != null) {
            if (blamesMissingDependency(asmProblems)) return null
            return asmProblems
        }

        return try {
            val scratch = object : ClassLoader(loader) {
                fun define(b: ByteArray): Class<*> = defineClass(null, b, 0, b.size)
            }
            scratch.define(bytes)
            null
        } catch (e: VerifyError) {
            "VerifyError (real JVM verifier): ${e.message}"
        } catch (e: Throwable) {
            null
        }
    }


    // ---------------------------------------------------------------------
    // Pass A: known-class descriptor replacement (e.g. SimpleDateFormat)
    // ---------------------------------------------------------------------

    private const val REPLACEMENT_PATH = "xyz/nulldev/androidcompat/replace"
    private val classesToReplace = listOf("java/text/SimpleDateFormat")

    private fun String?.replaceDirectly() =
        when (this) {
            null -> null
            in classesToReplace -> "$REPLACEMENT_PATH/$this"
            else -> this
        }

    private fun String?.replaceIndirectly(): String? {
        if (this == null) return null
        var classReference: String = this
        classesToReplace.forEach {
            classReference = classReference.replace(it, "$REPLACEMENT_PATH/$it")
        }
        return classReference
    }

    /**
     * Applies the replacements to a class kept from its original bytes, so its
     * declarations still match the rewritten call sites in the other classes.
     */
    private fun remapReplaced(bytes: ByteArray): ByteArray {
        val writer = ClassWriter(0)
        val mapping = classesToReplace.associateWith { "$REPLACEMENT_PATH/$it" }
        ClassReader(bytes).accept(ClassRemapper(writer, SimpleRemapper(mapping)), 0)
        return writer.toByteArray()
    }

    private fun rewriteReplacedReferences(cn: ClassNode) {
        for (field in cn.fields) {
            field.desc = field.desc.replaceIndirectly() ?: field.desc
        }
        for (method in cn.methods) {
            method.desc = method.desc.replaceIndirectly() ?: method.desc
            var node = method.instructions.first
            while (node != null) {
                when (node) {
                    is TypeInsnNode -> node.desc = node.desc.replaceDirectly() ?: node.desc
                    is MethodInsnNode -> {
                        node.owner = node.owner.replaceDirectly() ?: node.owner
                        node.desc = node.desc.replaceIndirectly() ?: node.desc
                    }
                    is FieldInsnNode -> node.desc = node.desc.replaceIndirectly() ?: node.desc
                    else -> {}
                }
                node = node.next
            }
        }
    }

    // ---------------------------------------------------------------------
    // Pass A2: CloudStream `Requests` an extension builds itself
    // ---------------------------------------------------------------------

    private const val REQUESTS = "com/lagradost/nicehttp/Requests"
    private const val REQUESTS_HOOK = "com/aayush262/dartotsu_extension_bridge/PluginRequests"

    /**
     * A `Requests()` built by the extension gets a plain OkHttp client without
     * the app's cookies, Cloudflare solver, DoH or proxy. After each
     * `new Requests(...)` whose result stays on the stack, hand it to
     * `PluginRequests.adopt`, which puts the shared network on its client.
     */
    private fun adoptPluginRequests(cn: ClassNode, jarLabel: String) {
        if (cn.name.startsWith("com/lagradost/nicehttp/")) return
        for (method in cn.methods) {
            val calls = method.instructions.toArray().filterIsInstance<MethodInsnNode>().filter {
                it.opcode == Opcodes.INVOKESPECIAL && it.owner == REQUESTS && it.name == "<init>"
            }
            if (calls.isEmpty()) continue
            val frames = try {
                Analyzer(ProvenanceInterpreter()).analyze(cn.name, method)
            } catch (_: Throwable) {
                continue
            }
            val targets = calls.filter { call ->
                val frame = frames[method.instructions.indexOf(call)] ?: return@filter false
                val receiver = frame.stackSize - 1 - Type.getArgumentTypes(call.desc).size
                if (receiver < 1) return@filter false
                val created = frame.getStack(receiver).insns.singleOrNull()
                created is TypeInsnNode && created.opcode == Opcodes.NEW &&
                        frame.getStack(receiver - 1).insns.singleOrNull() === created
            }
            for (call in targets) {
                method.instructions.insert(call, InsnList().apply {
                    add(InsnNode(Opcodes.DUP))
                    add(MethodInsnNode(Opcodes.INVOKESTATIC, REQUESTS_HOOK, "adopt", "(L$REQUESTS;)V", false))
                })
            }
            if (targets.isNotEmpty()) {
                Logger.log("[$jarLabel] ${cn.name}.${method.name}: shared network on ${targets.size} Requests", LogLevel.INFO)
            }
        }
    }

    // ---------------------------------------------------------------------
    // Pass A3: calls into Android UI members the stubs don't have
    // ---------------------------------------------------------------------

    private val uiPackages = listOf(
        "android/widget/", "android/view/",
        "android/app/", "android/text/", "androidx/",
    )

    /**
     * Settings screens and dialogs touch far more of the Android UI API than
     * the stubs implement. A call to a member the runtime doesn't have would
     * throw `NoSuchMethodError` and abort the whole screen, so it's replaced
     * with popping its arguments and pushing a default result.
     */
    private fun skipMissingUiCalls(
        cn: ClassNode,
        ownClasses: Set<String>,
        runtimeLoader: ClassLoader,
        resolved: MutableMap<String, Boolean>,
        jarLabel: String,
    ) {
        var skipped = 0
        for (method in cn.methods) {
            for (insn in method.instructions.toArray()) {
                if (insn !is MethodInsnNode || insn.name == "<init>") continue
                if (uiPackages.none { insn.owner.startsWith(it) } || insn.owner in ownClasses) continue
                val key = "${insn.owner}.${insn.name}${insn.desc}"
                if (resolved.getOrPut(key) { methodResolves(runtimeLoader, insn.owner, insn.name, insn.desc) }) continue

                val replacement = InsnList()
                for (arg in Type.getArgumentTypes(insn.desc).reversed()) {
                    replacement.add(InsnNode(if (arg.size == 2) Opcodes.POP2 else Opcodes.POP))
                }
                if (insn.opcode != Opcodes.INVOKESTATIC) replacement.add(InsnNode(Opcodes.POP))
                defaultValue(Type.getReturnType(insn.desc))?.let(replacement::add)
                method.instructions.insertBefore(insn, replacement)
                method.instructions.remove(insn)
                skipped++
            }
        }
        if (skipped > 0) {
            Logger.log("[$jarLabel] ${cn.name}: skipped $skipped call(s) to missing Android UI members", LogLevel.INFO)
        }
    }

    private fun fixInterfaceMethodRefs(
        classNodes: Map<String, ClassNode>,
        runtimeLoader: ClassLoader,
        jarLabel: String,
    ) {
        val cache = HashMap<String, Boolean?>()
        var fixedCount = 0

        fun isInterface(owner: String): Boolean? {
            if (cache.containsKey(owner)) return cache[owner]
            val local = classNodes[owner]
            if (local != null) {
                val res = (local.access and Opcodes.ACC_INTERFACE) != 0
                cache[owner] = res
                return res
            }
            val res = try {
                Class.forName(owner.replace('/', '.'), false, runtimeLoader).isInterface
            } catch (_: Throwable) {
                null
            }
            cache[owner] = res
            return res
        }

        for (cn in classNodes.values) {
            for (method in cn.methods) {
                var node = method.instructions.first
                while (node != null) {
                    if (node is MethodInsnNode &&
                        (node.opcode == Opcodes.INVOKESTATIC || node.opcode == Opcodes.INVOKESPECIAL) &&
                        node.name != "<init>"
                    ) {
                        val actualItf = isInterface(node.owner)
                        if (actualItf != null && actualItf != node.itf) {
                            node.itf = actualItf
                            fixedCount++
                        }
                    }
                    node = node.next
                }
            }
        }
        if (fixedCount > 0) {
            Logger.log("[$jarLabel] Fixed $fixedCount interface methodref flag(s)", LogLevel.INFO)
        }
    }

    private fun defaultValue(type: Type): AbstractInsnNode? = when (type.sort) {
        Type.VOID -> null
        Type.FLOAT -> InsnNode(Opcodes.FCONST_0)
        Type.LONG -> InsnNode(Opcodes.LCONST_0)
        Type.DOUBLE -> InsnNode(Opcodes.DCONST_0)
        Type.ARRAY, Type.OBJECT -> InsnNode(Opcodes.ACONST_NULL)
        else -> InsnNode(Opcodes.ICONST_0)
    }

    private fun methodResolves(loader: ClassLoader, owner: String, name: String, desc: String): Boolean {
        val start = try {
            Class.forName(owner.replace('/', '.'), false, loader)
        } catch (_: ClassNotFoundException) {
            return false
        } catch (_: LinkageError) {
            return false
        } catch (_: Throwable) {
            return true
        }
        val seen = HashSet<Class<*>>()
        val queue = ArrayDeque<Class<*>>().apply { add(start) }
        try {
            while (queue.isNotEmpty()) {
                val c = queue.removeFirst()
                if (!seen.add(c)) continue
                if (c.declaredMethods.any { it.name == name && Type.getMethodDescriptor(it) == desc }) return true
                c.superclass?.let(queue::add)
                queue.addAll(c.interfaces)
            }
        } catch (_: Throwable) {
            return true
        }
        return false
    }

    // ---------------------------------------------------------------------
    // Pass B: self-instantiating singletons (NEW <super> instead of NEW <self>)
    // ---------------------------------------------------------------------

    private fun fixSelfInstantiatingSingletons(cn: ClassNode, jarLabel: String) {
        val superName = cn.superName ?: return

        for (method in cn.methods.toList()) {
            var node = method.instructions.first
            while (node != null) {
                if (node is TypeInsnNode && node.opcode == Opcodes.NEW && node.desc == superName) {
                    val newInsn = node

                    var scan = newInsn.next
                    var invoke: MethodInsnNode? = null
                    while (scan != null) {
                        if (scan is TypeInsnNode && scan.opcode == Opcodes.NEW) break
                        if (scan is MethodInsnNode &&
                            scan.opcode == Opcodes.INVOKESPECIAL &&
                            scan.owner == superName &&
                            scan.name == "<init>"
                        ) {
                            invoke = scan
                            break
                        }
                        scan = scan.next
                    }

                    if (invoke != null) {
                        var scan2 = invoke.next
                        var store: FieldInsnNode? = null
                        while (scan2 != null) {
                            if (scan2 is TypeInsnNode && scan2.opcode == Opcodes.NEW) break
                            if (scan2 is FieldInsnNode &&
                                (scan2.opcode == Opcodes.PUTSTATIC || scan2.opcode == Opcodes.PUTFIELD) &&
                                scan2.owner == cn.name &&
                                scan2.desc == "L${cn.name};"
                            ) {
                                store = scan2
                                break
                            }
                            scan2 = scan2.next
                        }

                        if (store != null) {
                            Logger.log("[$jarLabel] Fixed self-instantiating singleton: ${cn.name}", LogLevel.INFO)
                            val desc = invoke.desc
                            newInsn.desc = cn.name
                            invoke.owner = cn.name
                            ensureConstructor(cn, desc, superName, jarLabel)
                        }
                    }
                }
                node = node.next
            }
        }
    }

    // ---------------------------------------------------------------------
    // Pass B.5: clear erroneous ACC_ABSTRACT/ACC_INTERFACE flags
    // ---------------------------------------------------------------------

    /**
     * A class can never legally be the target of NEW anywhere in valid
     * bytecode if it's abstract or an interface — javac rejects that at
     * compile time. So if dex2jar has emitted a NEW targeting a class
     * whose own access flags still say abstract/interface, the FLAGS are
     * what's corrupted, not the NEW. Runs after NEW/INVOKESPECIAL repair
     * so it sees corrected targets.
     */
    private fun clearErroneousAbstractFlags(classNodes: Map<String, ClassNode>, jarLabel: String) {
        val instantiatedTargets = HashSet<String>()
        for (cn in classNodes.values) {
            for (method in cn.methods) {
                var node = method.instructions.first
                while (node != null) {
                    if (node is TypeInsnNode && node.opcode == Opcodes.NEW) {
                        instantiatedTargets += node.desc
                    }
                    node = node.next
                }
            }
        }
        for (target in instantiatedTargets) {
            val cn = classNodes[target] ?: continue
            val badFlags = cn.access and (Opcodes.ACC_ABSTRACT or Opcodes.ACC_INTERFACE)
            if (badFlags != 0) {
                Logger.log(
                    "[$jarLabel] Clearing erroneous abstract/interface flag on ${cn.name} " +
                            "(it is the target of a NEW elsewhere in this jar)",
                    LogLevel.INFO,
                )
                cn.access = cn.access and (Opcodes.ACC_ABSTRACT or Opcodes.ACC_INTERFACE).inv()
            }
        }
    }

    // ---------------------------------------------------------------------
    // Pass C: dataflow-based malformed-construction repair
    // ---------------------------------------------------------------------

    private class ProvenanceInterpreter : SourceInterpreter(Opcodes.ASM9) {
        override fun copyOperation(insn: AbstractInsnNode, value: SourceValue): SourceValue = value
    }

    private enum class TypeKind { CONCRETE, ABSTRACT_OR_INTERFACE, UNRESOLVABLE }

    /**
     * Tachiyomi/Aniyomi Filter base classes that are `abstract` in upstream
     * extensions-lib. The desktop bridge keeps `Filter.*` `open` so un-repaired
     * legacy JARs don't crash with InstantiationError, so we explicitly classify
     * them as abstract here to ensure Pass C consults the DEX oracle and restores
     * each extension's concrete Filter subclass (required by `filters.first { it is ... }`).
     */
    private val abstractFilterBaseTypes = setOf(
        "eu/kanade/tachiyomi/source/model/Filter\$Select",
        "eu/kanade/tachiyomi/source/model/Filter\$Text",
        "eu/kanade/tachiyomi/source/model/Filter\$CheckBox",
        "eu/kanade/tachiyomi/source/model/Filter\$TriState",
        "eu/kanade/tachiyomi/source/model/Filter\$Group",
        "eu/kanade/tachiyomi/source/model/Filter\$Sort",
        "eu/kanade/tachiyomi/source/model/Filter\$AutoComplete",
        "eu/kanade/tachiyomi/animesource/model/AnimeFilter\$Select",
        "eu/kanade/tachiyomi/animesource/model/AnimeFilter\$Text",
        "eu/kanade/tachiyomi/animesource/model/AnimeFilter\$CheckBox",
        "eu/kanade/tachiyomi/animesource/model/AnimeFilter\$TriState",
        "eu/kanade/tachiyomi/animesource/model/AnimeFilter\$Group",
        "eu/kanade/tachiyomi/animesource/model/AnimeFilter\$Sort",
    )

    private fun classifyType(internalName: String, loader: ClassLoader): TypeKind {
        if (internalName in abstractFilterBaseTypes) {
            return TypeKind.ABSTRACT_OR_INTERFACE
        }
        return try {
            val c = Class.forName(internalName.replace('/', '.'), false, loader)
            if (c.isInterface || java.lang.reflect.Modifier.isAbstract(c.modifiers)) {
                TypeKind.ABSTRACT_OR_INTERFACE
            } else {
                TypeKind.CONCRETE
            }
        } catch (_: Throwable) {
            TypeKind.UNRESOLVABLE
        }
    }

    private fun isConcreteInstantiable(internalName: String, loader: ClassLoader): Boolean =
        classifyType(internalName, loader) == TypeKind.CONCRETE

    private fun mostSpecificType(allTypes: Set<String>, loader: ClassLoader): String? {
        // Everything is an Object, so it never narrows the type - and a lone real type
        // needs no class loading (which fails for classes extending a sealed parent).
        val types = allTypes.filterTo(LinkedHashSet()) { it != "java/lang/Object" }.ifEmpty { allTypes }
        if (types.size == 1) return types.first()
        val resolved = types.mapNotNull { t ->
            try { t to Class.forName(t.replace('/', '.'), false, loader) } catch (_: Throwable) { null }
        }
        if (resolved.size != types.size) return null
        return resolved.firstOrNull { (_, c) -> resolved.all { (_, other) -> other.isAssignableFrom(c) } }?.first
    }

    private fun isConsistentCandidate(
        candidate: String,
        requiredTypes: Set<String>,
        classNodes: Map<String, ClassNode>,
        loader: ClassLoader,
    ): Boolean {
        if (!classNodes.containsKey(candidate) && classifyType(candidate, loader) != TypeKind.CONCRETE) return false
        return requiredTypes.all { required ->
            try {
                val reqClass = Class.forName(required.replace('/', '.'), false, loader)
                val candClass = Class.forName(candidate.replace('/', '.'), false, loader)
                reqClass.isAssignableFrom(candClass)
            } catch (_: Throwable) {
                false
            }
        }
    }

    /** Per-site fallback: optional positional lookup (only when counts match), then unique candidate. */
    private fun resolveDexCandidate(
        requiredTypes: Set<String>,
        invokeDesc: String,
        ordinal: Int?,
        dexTypesForMethod: List<String>?,
        classNodes: Map<String, ClassNode>,
        loader: ClassLoader,
    ): String? {
        if (dexTypesForMethod == null) return null

        if (ordinal != null) {
            val positional = dexTypesForMethod.getOrNull(ordinal)
            if (positional != null && isConsistentCandidate(positional, requiredTypes, classNodes, loader)) {
                return positional
            }
        }

        val candidates = dexTypesForMethod.distinct()
            .filter { isConsistentCandidate(it, requiredTypes, classNodes, loader) }
        candidates.singleOrNull()?.let { return it }

        val byDesc = candidates.filter { candidateName ->
            classNodes[candidateName]?.methods?.any { it.name == "<init>" && it.desc == invokeDesc } == true
        }
        return byDesc.singleOrNull()
    }

    private data class ConstructionSite(
        val newInsn: TypeInsnNode,
        val invoke: MethodInsnNode,
        val requiredTypes: Set<String>,
        val ordinal: Int,
        val invokeOrdinal: Int,
    )

    private fun collectRequiredTypes(
        newInsn: TypeInsnNode,
        invoke: MethodInsnNode,
        insns: InsnList,
        frames: Array<Frame<SourceValue>?>,
    ): Set<String> {
        val requiredTypes = LinkedHashSet<String>()
        requiredTypes += newInsn.desc
        requiredTypes += invoke.owner

        fun sourcedFromNew(v: SourceValue) = v.insns.contains(newInsn)

        for (i in 0 until insns.size()) {
            val consumer = insns.get(i)
            if (consumer === invoke) continue
            val frame = frames.getOrNull(i) ?: continue

            when (consumer) {
                is InsnNode -> if (consumer.opcode == Opcodes.AASTORE && frame.stackSize >= 3) {
                    val arrayRef = frame.getStack(frame.stackSize - 3)
                    val value = frame.getStack(frame.stackSize - 1)
                    if (sourcedFromNew(value)) {
                        val arrayProducers = arrayRef.insns.filterIsInstance<TypeInsnNode>()
                            .filter { it.opcode == Opcodes.ANEWARRAY }
                        if (arrayProducers.size == arrayRef.insns.size && arrayProducers.isNotEmpty()) {
                            val componentTypes = arrayProducers.map { it.desc }.toSet()
                            if (componentTypes.size == 1) requiredTypes += componentTypes.first()
                        }
                    }
                }
                is FieldInsnNode -> when (consumer.opcode) {
                    Opcodes.GETFIELD -> if (frame.stackSize >= 1 &&
                        sourcedFromNew(frame.getStack(frame.stackSize - 1))
                    ) {
                        requiredTypes += consumer.owner
                    }
                    Opcodes.PUTFIELD -> if (frame.stackSize >= 2) {
                        val objRef = frame.getStack(frame.stackSize - 2)
                        val value = frame.getStack(frame.stackSize - 1)
                        if (sourcedFromNew(objRef)) {
                            requiredTypes += consumer.owner
                        } else if (sourcedFromNew(value)) {
                            Type.getType(consumer.desc).takeIf { it.sort == Type.OBJECT }
                                ?.internalName?.let { requiredTypes += it }
                        }
                    }
                    Opcodes.PUTSTATIC -> if (frame.stackSize >= 1 &&
                        sourcedFromNew(frame.getStack(frame.stackSize - 1))
                    ) {
                        Type.getType(consumer.desc).takeIf { it.sort == Type.OBJECT }
                            ?.internalName?.let { requiredTypes += it }
                    }
                    else -> {}
                }
                is MethodInsnNode -> {
                    val argTypes = Type.getArgumentTypes(consumer.desc)
                    val isStatic = consumer.opcode == Opcodes.INVOKESTATIC
                    val totalOperands = argTypes.size + if (isStatic) 0 else 1
                    if (frame.stackSize >= totalOperands) {
                        val base = frame.stackSize - totalOperands
                        if (!isStatic && sourcedFromNew(frame.getStack(base))) {
                            requiredTypes += consumer.owner
                        }
                        for ((argIdx, argType) in argTypes.withIndex()) {
                            if (argType.sort != Type.OBJECT) continue
                            val slot = base + (if (isStatic) 0 else 1) + argIdx
                            if (sourcedFromNew(frame.getStack(slot))) {
                                requiredTypes += argType.internalName
                            }
                        }
                    }
                }
                is TypeInsnNode -> if (consumer.opcode == Opcodes.CHECKCAST &&
                    frame.stackSize >= 1 &&
                    sourcedFromNew(frame.getStack(frame.stackSize - 1))
                ) {
                    requiredTypes += consumer.desc
                }
                else -> {}
            }
        }
        return requiredTypes
    }

    /**
     * Order-preserving sequence alignment between JVM construction [sites] and
     * DEX oracle entries ([dexEntries], each `(owner, optionalInitDesc)`).
     *
     * Uses dynamic programming to find a strictly monotonic (order-preserving)
     * matching `i1 < i2 => j1 < j2` that maximizes:
     *   1. Matched concrete anchors (heavily weighted so known types lock down
     *      the alignment frame),
     *   2. Matched ambiguous sites (with bonus when the DEX `<init>` descriptor
     *      matches the JVM `INVOKESPECIAL <init>` descriptor),
     *   3. Minimum total index drift `sum |j - i|` as a tie-breaker.
     *
     * Unlike greedy nearest-neighbor matching, monotonic DP can NEVER invert or
     * shift sibling subclasses (such as multiple `Filter.Group` subclasses in a
     * filter list builder) even when dex2jar moves `NEW` instructions past their
     * argument-building loops.
     */
    private fun alignDexTypesForMethod(
        sites: List<ConstructionSite>,
        dexEntries: List<Pair<String, String?>>,
        resolvedConcrete: Map<TypeInsnNode, String>,
        classNodes: Map<String, ClassNode>,
        loader: ClassLoader,
    ): Map<TypeInsnNode, String> {
        if (sites.isEmpty() || dexEntries.isEmpty()) return emptyMap()

        val n = sites.size
        val m = dexEntries.size

        // Guard against pathological O(n*m) memory/time on huge methods.
        if (n.toLong() * m.toLong() > 2_000_000L) {
            return alignDexTypesGreedyMonotonic(sites, dexEntries, resolvedConcrete, classNodes, loader)
        }

        fun matchScore(siteIdx: Int, dexIdx: Int): Long {
            val site = sites[siteIdx]
            val (dexType, dexDesc) = dexEntries[dexIdx]
            val fixed = resolvedConcrete[site.newInsn]
            val driftPenalty = kotlin.math.abs(dexIdx - siteIdx).toLong()
            if (fixed != null) {
                if (dexType != fixed) return Long.MIN_VALUE
                val descBonus = if (dexDesc != null && dexDesc == site.invoke.desc) 500L else 0L
                return 100_000L + descBonus - driftPenalty
            }
            if (!isConsistentCandidate(dexType, site.requiredTypes, classNodes, loader)) {
                return Long.MIN_VALUE
            }
            val descBonus = if (dexDesc != null && dexDesc == site.invoke.desc) 2_000L else 0L
            return 10_000L + descBonus - driftPenalty
        }

        val cols = m + 1
        val dp = LongArray((n + 1) * cols)
        // Choice byte: 0 = skip site (up), 1 = skip dex (left), 2 = match (diag)
        val choice = ByteArray((n + 1) * cols)

        for (i in 1..n) {
            val rowOff = i * cols
            val prevRowOff = (i - 1) * cols
            for (j in 1..m) {
                var best = dp[prevRowOff + j]
                var ch: Byte = 0
                val left = dp[rowOff + (j - 1)]
                if (left > best) {
                    best = left
                    ch = 1
                }
                val ms = matchScore(i - 1, j - 1)
                if (ms != Long.MIN_VALUE) {
                    val diag = dp[prevRowOff + (j - 1)] + ms
                    if (diag > best) {
                        best = diag
                        ch = 2
                    }
                }
                dp[rowOff + j] = best
                choice[rowOff + j] = ch
            }
        }

        val result = LinkedHashMap<TypeInsnNode, String>()
        var i = n
        var j = m
        while (i > 0 && j > 0) {
            when (choice[i * cols + j].toInt()) {
                2 -> {
                    val site = sites[i - 1]
                    if (resolvedConcrete[site.newInsn] == null) {
                        result[site.newInsn] = dexEntries[j - 1].first
                    }
                    i--
                    j--
                }
                1 -> j--
                else -> i--
            }
        }
        return result
    }

    private fun alignDexTypesGreedyMonotonic(
        sites: List<ConstructionSite>,
        dexEntries: List<Pair<String, String?>>,
        resolvedConcrete: Map<TypeInsnNode, String>,
        classNodes: Map<String, ClassNode>,
        loader: ClassLoader,
    ): Map<TypeInsnNode, String> {
        val result = LinkedHashMap<TypeInsnNode, String>()
        var cursor = 0
        for (site in sites) {
            val fixed = resolvedConcrete[site.newInsn]
            for (j in cursor until dexEntries.size) {
                val (dexType, _) = dexEntries[j]
                val ok = if (fixed != null) {
                    dexType == fixed
                } else {
                    isConsistentCandidate(dexType, site.requiredTypes, classNodes, loader)
                }
                if (ok) {
                    if (fixed == null) result[site.newInsn] = dexType
                    cursor = j + 1
                    break
                }
            }
        }
        return result
    }
    // 5150 instructions analyzed in ~2.4s; 18239 instructions (a real
    // extension's giant generated dispatch method) didn't finish in 40s and
    // was still climbing. This sits with a wide safety margin above the
    // former and well below the latter.
    private const val MAX_REPAIR_METHOD_SIZE = 8000

    private fun repairMalformedConstructions(
        cn: ClassNode,
        classNodes: Map<String, ClassNode>,
        loader: ClassLoader,
        constructorsNeeded: MutableSet<Pair<String, String>>,
        jarLabel: String,
        dexConstructions: Map<String, DexMethodConstructions>,
    ) {
        for (method in cn.methods) {
            method.maxStack += method.instructions.size() + 16

            // ProvenanceInterpreter's merge keeps a growing set of possible
            // producer instructions per stack/local slot, unlike ASM's own
            // COMPUTE_FRAMES (bounded common-supertype merges) used later to
            // write the class - on a method this large that scales far worse
            // than linearly and can run for minutes, hanging the whole
            // conversion (and everything awaiting it) for one extension.
            // Methods this size essentially never need this repair anyway,
            // so skip it rather than risk the hang; COMPUTE_FRAMES still
            // handles the method fine on its own.
            if (method.instructions.size() > MAX_REPAIR_METHOD_SIZE) {
                Logger.log(
                    "[$jarLabel] ${cn.name}.${method.name}${method.desc} has ${method.instructions.size()} " +
                            "instructions, skipping construction repair for this method to avoid a pathological analysis",
                    LogLevel.WARNING,
                )
                continue
            }

            val frames: Array<Frame<SourceValue>?> = try {
                @Suppress("UNCHECKED_CAST")
                Analyzer(ProvenanceInterpreter()).analyze(cn.name, method) as Array<Frame<SourceValue>?>
            } catch (e: Throwable) {
                Logger.log(
                    "[$jarLabel] Provenance analysis failed for ${cn.name}.${method.name}${method.desc}: " +
                            "${e.javaClass.simpleName}: ${e.message}, skipping construction repair for this method",
                    LogLevel.ERROR,
                )
                continue
            }

            val insns = method.instructions
            val newOrdinal = LinkedHashMap<TypeInsnNode, Int>()
            val invokeOrder = LinkedHashMap<MethodInsnNode, Int>()
            run {
                var ordinal = 0
                var initOrd = 0
                for (i in 0 until insns.size()) {
                    val insn = insns.get(i)
                    if (insn is TypeInsnNode && insn.opcode == Opcodes.NEW) {
                        newOrdinal[insn] = ordinal
                        ordinal++
                    } else if (insn is MethodInsnNode && insn.opcode == Opcodes.INVOKESPECIAL && insn.name == "<init>") {
                        invokeOrder[insn] = initOrd
                        initOrd++
                    }
                }
            }

            val dexKey = "${cn.name}#${method.name}#${method.desc}"
            val dexMethodData = dexConstructions[dexKey]
            val dexInitEntries: List<Pair<String, String?>>? = dexMethodData?.initCalls
                ?.takeIf { it.isNotEmpty() }
                ?.map { it.first to it.second }
            val dexNewTypes: List<String>? = dexMethodData?.newInstances?.takeIf { it.isNotEmpty() }
            val dexTypesForFallback: List<String>? = dexInitEntries?.map { it.first } ?: dexNewTypes

            // Pair each INVOKESPECIAL <init> with whatever actually
            // produces its receiver stack slot.
            val newToInit = LinkedHashMap<TypeInsnNode, MethodInsnNode>()
            for (i in 0 until insns.size()) {
                val insn = insns.get(i)
                if (insn is MethodInsnNode && insn.opcode == Opcodes.INVOKESPECIAL && insn.name == "<init>") {
                    val frame = frames.getOrNull(i)
                    if (frame == null) {
                        Logger.log(
                            "[$jarLabel] No frame at instruction $i (${cn.name}.${method.name}) for an " +
                                    "INVOKESPECIAL <init> — likely unreachable code post-analysis, skipping this call",
                            LogLevel.ERROR,
                        )
                        continue
                    }
                    val argCount = Type.getArgumentTypes(insn.desc).size
                    val receiverPos = frame.stackSize - argCount - 1
                    if (receiverPos < 0) continue
                    val producers = frame.getStack(receiverPos).insns
                    val newProducers = producers.filterIsInstance<TypeInsnNode>().filter { it.opcode == Opcodes.NEW }
                    val isInstanceMethod = (method.access and Opcodes.ACC_STATIC) == 0
                    when {
                        newProducers.isEmpty() && isInstanceMethod &&
                                producers.all { it is VarInsnNode && it.opcode == Opcodes.ALOAD && it.`var` == 0 } -> {
                            fixDelegatingSuperCall(cn, method, insn, constructorsNeeded, classNodes, jarLabel)
                        }
                        newProducers.isEmpty() -> {
                            val producerDescriptions = producers.joinToString { p ->
                                "${p.javaClass.simpleName}(opcode=${p.opcode})"
                            }.ifEmpty { "(no producers found — receiverPos may be wrong)" }
                            Logger.log(
                                "[$jarLabel] INVOKESPECIAL <init> at ${cn.name}.${method.name}:$i has a receiver " +
                                        "that is neither NEW nor `this` — producers: $producerDescriptions. " +
                                        "This construction site is NOT being repaired.",
                                LogLevel.ERROR,
                            )
                        }
                        newProducers.size == producers.size -> {
                            for (producer in newProducers) newToInit[producer] = insn
                        }
                        else -> {
                            Logger.log(
                                "[$jarLabel] INVOKESPECIAL <init> receiver at ${cn.name}.${method.name}:$i has " +
                                        "mixed producers (not all NEW) — skipping pairing for this call",
                                LogLevel.ERROR,
                            )
                        }
                    }
                }
            }
            if (newToInit.isEmpty()) continue

            // Compute evidence for every site up front, ordered by INVOKESPECIAL <init>
            // position so it aligns directly with DEX's post-argument INVOKE_DIRECT <init> order.
            val sites = newToInit.entries
                .sortedWith(compareBy<Map.Entry<TypeInsnNode, MethodInsnNode>> { invokeOrder[it.value] ?: Int.MAX_VALUE }
                    .thenBy { newOrdinal[it.key] ?: Int.MAX_VALUE })
                .map { (newInsn, invoke) ->
                    ConstructionSite(
                        newInsn = newInsn,
                        invoke = invoke,
                        requiredTypes = collectRequiredTypes(newInsn, invoke, insns, frames),
                        ordinal = newOrdinal[newInsn] ?: 0,
                        invokeOrdinal = invokeOrder[invoke] ?: 0,
                    )
                }

            // Sites already resolvable purely from jar-side evidence
            // (concrete, unambiguous) act as fixed anchors for alignment.
            val resolvedConcrete = LinkedHashMap<TypeInsnNode, String>()
            for (site in sites) {
                val owner = mostSpecificType(site.requiredTypes, loader) ?: continue
                if (classifyType(owner, loader) == TypeKind.CONCRETE) {
                    resolvedConcrete[site.newInsn] = owner
                }
            }
            val alignment: Map<TypeInsnNode, String> = when {
                dexInitEntries != null -> {
                    alignDexTypesForMethod(sites, dexInitEntries, resolvedConcrete, classNodes, loader)
                }
                dexNewTypes != null -> {
                    val newOrderedSites = sites.sortedBy { it.ordinal }
                    alignDexTypesForMethod(
                        newOrderedSites,
                        dexNewTypes.map { it to null },
                        resolvedConcrete,
                        classNodes,
                        loader,
                    )
                }
                else -> emptyMap()
            }
            val initCountsMatch = dexInitEntries != null && dexInitEntries.size == sites.size
            for ((siteIndex, site) in sites.withIndex()) {
                val newInsn = site.newInsn
                val invoke = site.invoke
                val requiredTypes = site.requiredTypes
                val ordinal = site.ordinal

                val correctOwner = mostSpecificType(requiredTypes, loader)

                fun resolveViaOracle(): String? =
                    alignment[newInsn]
                        ?: resolveDexCandidate(
                            requiredTypes = requiredTypes,
                            invokeDesc = invoke.desc,
                            ordinal = if (initCountsMatch) siteIndex else null,
                            dexTypesForMethod = dexTypesForFallback,
                            classNodes = classNodes,
                            loader = loader,
                        )

                if (correctOwner == null) {
                    if (requiredTypes.size > 1) {
                        val dexCandidate = resolveViaOracle()
                        if (dexCandidate != null) {
                            applyConstructionFix(cn, method, newInsn, invoke, dexCandidate, constructorsNeeded, classNodes, jarLabel, viaOracle = true)
                        } else {
                            Logger.log(
                                "[$jarLabel] Ambiguous construction in ${cn.name}.${method.name}: " +
                                        "NEW/INVOKESPECIAL pair used with conflicting required types $requiredTypes, " +
                                        "no dex-oracle candidate (alignment or fallback), skipping",
                                LogLevel.ERROR,
                            )
                        }
                    }
                    continue
                }

                when (classifyType(correctOwner, loader)) {
                    TypeKind.CONCRETE -> {
                        applyConstructionFix(cn, method, newInsn, invoke, correctOwner, constructorsNeeded, classNodes, jarLabel, viaOracle = false)
                    }
                    TypeKind.ABSTRACT_OR_INTERFACE -> {
                        val dexCandidate = resolveViaOracle()
                        if (dexCandidate != null) {
                            applyConstructionFix(cn, method, newInsn, invoke, dexCandidate, constructorsNeeded, classNodes, jarLabel, viaOracle = true)
                        } else {
                            Logger.log(
                                "[$jarLabel] Construction in ${cn.name}.${method.name} requires $correctOwner, " +
                                        "which is abstract/an interface — the real concrete class dex2jar erased " +
                                        "cannot be recovered (evidence collapsed to the placeholder type itself, and " +
                                        "neither alignment nor the positional/unique-candidate fallback resolved it), " +
                                        "skipping rather than instantiate an illegal type. requiredTypes evidence: " +
                                        "$requiredTypes, ordinal=$ordinal",
                                LogLevel.ERROR,
                            )
                        }
                    }
                    TypeKind.UNRESOLVABLE -> {
                        val dexCandidate = resolveViaOracle()
                        if (dexCandidate != null) {
                            applyConstructionFix(cn, method, newInsn, invoke, dexCandidate, constructorsNeeded, classNodes, jarLabel, viaOracle = true)
                        } else {
                            Logger.log(
                                "[$jarLabel] Construction in ${cn.name}.${method.name} requires $correctOwner, " +
                                        "which could not be resolved on the classpath — cannot repair. " +
                                        "requiredTypes evidence: $requiredTypes, ordinal=$ordinal",
                                LogLevel.ERROR,
                            )
                        }
                    }
                }
            }
        }
    }

    /**
     * Fixes a corrupted super()/this() delegation call: `ALOAD_0` (the
     * `this` reference) consumed by `INVOKESPECIAL <init>` inside a
     * constructor, where the owner is neither the class itself nor its
     * declared superclass. Deterministic repair — the two legal
     * candidates disambiguate by checking whether this class already
     * declares a different constructor matching the call's descriptor
     * (this() delegation) or not (super() delegation).
     */
    private fun fixDelegatingSuperCall(
        cn: ClassNode,
        method: MethodNode,
        invoke: MethodInsnNode,
        constructorsNeeded: MutableSet<Pair<String, String>>,
        classNodes: Map<String, ClassNode>,
        jarLabel: String,
    ) {
        if (method.name != "<init>") return
        val superName = cn.superName ?: return
        if (invoke.owner == cn.name || invoke.owner == superName) return

        val isThisCall = cn.methods.any { it.name == "<init>" && it.desc == invoke.desc && it !== method }
        val correctOwner = if (isThisCall) cn.name else superName

        Logger.log(
            "[$jarLabel] Repairing corrupted super()/this() delegation in ${cn.name}.${method.name}: " +
                    "INVOKESPECIAL ${invoke.owner}.<init> -> $correctOwner.<init>",
            LogLevel.INFO,
        )
        invoke.owner = correctOwner
        if (classNodes.containsKey(correctOwner)) {
            constructorsNeeded += correctOwner to invoke.desc
        }
    }

    private fun applyConstructionFix(
        cn: ClassNode,
        method: MethodNode,
        newInsn: TypeInsnNode,
        invoke: MethodInsnNode,
        correctOwner: String,
        constructorsNeeded: MutableSet<Pair<String, String>>,
        classNodes: Map<String, ClassNode>,
        jarLabel: String,
        viaOracle: Boolean,
    ) {
        val source = if (viaOracle) "DEX oracle" else "jar-side evidence"
        if (newInsn.desc != correctOwner) {
            Logger.log(
                "[$jarLabel] Repairing malformed construction in ${cn.name}.${method.name} (via $source): " +
                        "NEW ${newInsn.desc} -> NEW $correctOwner",
                LogLevel.INFO,
            )
            newInsn.desc = correctOwner
        }
        if (invoke.owner != correctOwner) {
            Logger.log(
                "[$jarLabel] Repairing malformed construction in ${cn.name}.${method.name} (via $source): " +
                        "INVOKESPECIAL ${invoke.owner}.<init> -> $correctOwner.<init>",
                LogLevel.INFO,
            )
            invoke.owner = correctOwner
        }
        // Only this jar's own classes might be missing a constructor
        // (dex2jar sometimes drops them). External classes already have
        // real constructors; never try to synthesize into one.
        if (classNodes.containsKey(correctOwner)) {
            constructorsNeeded += correctOwner to invoke.desc
        }
    }

    // ---------------------------------------------------------------------
    // Pass D: constructor synthesis
    // ---------------------------------------------------------------------

    private fun ensureConstructor(cn: ClassNode, desc: String, superName: String, jarLabel: String) {
        if (cn.methods.any { it.name == "<init>" && it.desc == desc }) return

        val ctor = MethodNode(Opcodes.ASM9, Opcodes.ACC_PUBLIC, "<init>", desc, null, null)
        val insns = InsnList()
        insns.add(VarInsnNode(Opcodes.ALOAD, 0))

        var localIndex = 1
        for (argType in Type.getArgumentTypes(desc)) {
            insns.add(VarInsnNode(argType.getOpcode(Opcodes.ILOAD), localIndex))
            localIndex += argType.size
        }
        insns.add(MethodInsnNode(Opcodes.INVOKESPECIAL, superName, "<init>", desc, false))
        insns.add(InsnNode(Opcodes.RETURN))

        ctor.instructions = insns
        ctor.maxStack = localIndex
        ctor.maxLocals = localIndex

        cn.methods.add(ctor)
        Logger.log("[$jarLabel] Synthesized constructor ${cn.name}.<init>$desc", LogLevel.INFO)
    }
}