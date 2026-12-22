package com.anymex.desktop

import org.objectweb.asm.ClassReader
import org.objectweb.asm.ClassWriter
import org.objectweb.asm.Opcodes
import org.objectweb.asm.Type
import org.objectweb.asm.tree.ClassNode
import org.objectweb.asm.tree.FieldInsnNode
import org.objectweb.asm.tree.FrameNode
import org.objectweb.asm.tree.InsnList
import org.objectweb.asm.tree.InsnNode
import org.objectweb.asm.tree.LabelNode
import org.objectweb.asm.tree.LdcInsnNode
import org.objectweb.asm.tree.LineNumberNode
import org.objectweb.asm.tree.MethodInsnNode
import org.objectweb.asm.tree.MethodNode
import org.objectweb.asm.tree.TypeInsnNode
import org.objectweb.asm.tree.VarInsnNode
import org.objectweb.asm.tree.analysis.Analyzer
import org.objectweb.asm.tree.analysis.SourceInterpreter
import java.io.File
import java.io.FileOutputStream
import java.util.jar.JarEntry
import java.util.jar.JarFile
import java.util.jar.JarOutputStream

object JarFixer {

    private const val FIX_MARKER = "META-INF/anymex-jarfixed-v7"
    private const val GRAPHICS_OK_MARKER = "META-INF/anymex-graphics-v1"
    private const val FILTERS_OK_MARKER = "META-INF/anymex-filters-v2"

    private val erasedFilterBases = setOf(
        "eu/kanade/tachiyomi/source/model/Filter\$Select",
        "eu/kanade/tachiyomi/source/model/Filter\$Text",
        "eu/kanade/tachiyomi/source/model/Filter\$CheckBox",
        "eu/kanade/tachiyomi/source/model/Filter\$TriState",
        "eu/kanade/tachiyomi/source/model/Filter\$Group",
        "eu/kanade/tachiyomi/source/model/Filter\$Sort",
        "eu/kanade/tachiyomi/source/model/Filter\$AutoComplete",
    )

    fun isFixed(jar: File): Boolean = try {
        JarFile(jar).use { jf -> 
            jf.getJarEntry(FIX_MARKER) != null
        }
    } catch (e: Exception) {
        false
    }

    /**
     * Detects extension JARs converted before BytecodeEditor used post-order
     * DEX `<init>` monotonic alignment (`anymex-filters-v2`):
     * 1. Legacy JARs with erased `NEW Filter$Select`/`Group`/etc. in place.
     * 2. Pre-v2 JARs defining 2+ concrete subclasses of any single `Filter$*`
     *    base (where the older greedy `claimNearest` could swap sibling filter
     *    subclasses like MangaDot's `a0`/`m5`/`t5`/`h0`/`a1`).
     */
    fun hasErasedFilterSubclasses(jar: File): Boolean = try {
        JarFile(jar).use { jf ->
            if (jf.getJarEntry(FILTERS_OK_MARKER) != null) return false
            val subclassesByBase = HashMap<String, Int>()
            val entries = jf.entries()
            while (entries.hasMoreElements()) {
                val entry = entries.nextElement()
                if (entry.isDirectory || !entry.name.endsWith(".class")) continue
                val data = jf.getInputStream(entry).readBytes()
                val cn = ClassNode()
                try {
                    ClassReader(data).accept(cn, ClassReader.SKIP_DEBUG or ClassReader.SKIP_FRAMES)
                } catch (_: Throwable) {
                    continue
                }
                if ((cn.access and (Opcodes.ACC_ABSTRACT or Opcodes.ACC_INTERFACE)) == 0 &&
                    cn.superName in erasedFilterBases
                ) {
                    val count = (subclassesByBase[cn.superName] ?: 0) + 1
                    subclassesByBase[cn.superName] = count
                    if (count >= 2) {
                        return true
                    }
                }
                for (mn in cn.methods) {
                    val insns = mn.instructions
                    for (i in 0 until insns.size()) {
                        val insn = insns[i]
                        if (insn is TypeInsnNode &&
                            insn.opcode == Opcodes.NEW &&
                            insn.desc in erasedFilterBases
                        ) {
                            return true
                        }
                    }
                }
            }
            false
        }
    } catch (_: Throwable) {
        false
    }

    /**
     * Detects extension JARs converted by older builds where BytecodeEditor's
     * skipMissingUiCalls stripped android.graphics calls (Canvas.drawBitmap,
     * Rect.set, Bitmap.compress) into POP instructions because android.graphics
     * was previously unimplemented.
     */
    fun hasStrippedGraphics(jar: File): Boolean = try {
        JarFile(jar).use { jf ->
            if (jf.getJarEntry(GRAPHICS_OK_MARKER) != null) return false
            var usesGraphicsPipeline = false
            var hasGraphicsDrawOrCompress = false
            var hasStrippedPopRunInGraphicsMethod = false

            val entries = jf.entries()
            while (entries.hasMoreElements()) {
                val entry = entries.nextElement()
                if (entry.isDirectory || !entry.name.endsWith(".class")) continue
                val data = jf.getInputStream(entry).readBytes()
                val cn = ClassNode()
                try {
                    ClassReader(data).accept(cn, ClassReader.SKIP_DEBUG or ClassReader.SKIP_FRAMES)
                } catch (_: Throwable) {
                    continue
                }
                for (mn in cn.methods) {
                    var methodTouchesGraphics = false
                    var consecutivePops = 0
                    var maxConsecutivePops = 0
                    val insns = mn.instructions
                    for (i in 0 until insns.size()) {
                        val insn = insns[i]
                        when (insn) {
                            is TypeInsnNode -> {
                                if (insn.desc == "android/graphics/Canvas" ||
                                    insn.desc == "android/graphics/Rect"
                                ) {
                                    usesGraphicsPipeline = true
                                    methodTouchesGraphics = true
                                }
                            }
                            is FieldInsnNode -> {
                                if (insn.owner == "android/graphics/Bitmap\$CompressFormat") {
                                    usesGraphicsPipeline = true
                                    methodTouchesGraphics = true
                                }
                            }
                            is MethodInsnNode -> {
                                if (insn.owner == "android/graphics/BitmapFactory" ||
                                    insn.owner == "android/graphics/Canvas" ||
                                    insn.owner == "android/graphics/Bitmap"
                                ) {
                                    methodTouchesGraphics = true
                                    if (insn.owner == "android/graphics/BitmapFactory" ||
                                        insn.owner == "android/graphics/Canvas"
                                    ) {
                                        usesGraphicsPipeline = true
                                    }
                                    if ((insn.owner == "android/graphics/Canvas" && insn.name.startsWith("draw")) ||
                                        (insn.owner == "android/graphics/Bitmap" && insn.name == "compress")
                                    ) {
                                        hasGraphicsDrawOrCompress = true
                                    }
                                }
                            }
                        }
                        if (insn.opcode == Opcodes.POP || insn.opcode == Opcodes.POP2) {
                            consecutivePops++
                            if (consecutivePops > maxConsecutivePops) {
                                maxConsecutivePops = consecutivePops
                            }
                        } else if (insn !is LabelNode && insn !is LineNumberNode && insn !is FrameNode) {
                            consecutivePops = 0
                        }
                    }
                    if (methodTouchesGraphics && maxConsecutivePops >= 3) {
                        hasStrippedPopRunInGraphicsMethod = true
                    }
                }
            }
            (usesGraphicsPipeline && !hasGraphicsDrawOrCompress) || hasStrippedPopRunInGraphicsMethod
        }
    } catch (_: Throwable) {
        false
    }

    fun fixStackmapFrames(jar: File) {
        val appLoader = Thread.currentThread().contextClassLoader ?: javaClass.classLoader

        @Suppress("UNUSED_VARIABLE")
        val loader = java.net.URLClassLoader(arrayOf(jar.toURI().toURL()), appLoader)
        try {
            val classes = LinkedHashMap<String, ClassNode>()
            val originalBytes = HashMap<String, ByteArray>()
            val others = mutableListOf<Pair<String, ByteArray>>()
            val needInit = mutableSetOf<Pair<String, String>>()
            JarFile(jar).use { jf ->
                val e = jf.entries()
                while (e.hasMoreElements()) {
                    val entry = e.nextElement()
                    if (entry.isDirectory) continue
                    val data = jf.getInputStream(entry).readBytes()
                    if (entry.name.endsWith(".class")) {
                        try {
                            val cn = ClassNode()
                            ClassReader(data).accept(cn, 0)
                            classes[entry.name] = cn
                            originalBytes[entry.name] = data
                        } catch (_: Throwable) {
                            others.add(entry.name to data)
                        }
                    } else {
                        others.add(entry.name to data)
                    }
                }
            }

            val plainBefore = HashMap<String, ByteArray?>()
            classes.forEach { (name, cn) ->
                try {
                    plainBefore[name] = ClassWriter(0).apply { cn.accept(this) }.toByteArray()
                } catch (_: Throwable) {
                    plainBefore[name] = null
                }
            }

            classes.values.forEach { cn ->
                fixWrongInitOwner(cn, needInit, classes)
            }
            fixUniqueErasedFilters(classes, needInit)
            fixBogusInterceptors(classes)
            fixDeadExtensionDomains(classes)
            fixInterfaceMethodRefs(classes, appLoader)

            classes.values.forEach { cn ->
                cn.methods.forEach { mn ->
                    val insns = mn.instructions
                    for (i in 0 until insns.size()) {
                        val insn = insns[i]
                        if (insn is MethodInsnNode && insn.opcode == Opcodes.INVOKESPECIAL && insn.name == "<init>") {
                            if (classes.containsKey(insn.owner + ".class")) {
                                needInit.add(insn.owner to insn.desc)
                            }
                        }
                    }
                }
            }

            classes.values.forEach { cn ->
                if ((cn.access and Opcodes.ACC_INTERFACE) == 0) {
                    val hasAnyInit = cn.methods.any { it.name == "<init>" }
                    if (!hasAnyInit) {
                        needInit.add(cn.name to "()V")
                    }
                }
            }

            fun hasRuntimeConstructor(internalName: String, ctorDesc: String): Boolean = try {
                val c = Class.forName(internalName.replace('/', '.'), false, appLoader)
                c.declaredConstructors.any { Type.getConstructorDescriptor(it) == ctorDesc }
            } catch (_: Throwable) {
                false
            }

            var changed = true
            while (changed) {
                changed = false
                needInit.toList().forEach { (internal, desc) ->
                    val cn = classes[internal + ".class"] ?: return@forEach
                    if (cn.access and Opcodes.ACC_INTERFACE != 0) return@forEach
                    val has = cn.methods.any { it.name == "<init>" && it.desc == desc }
                    if (!has) {
                        val superName = cn.superName ?: "java/lang/Object"
                        val superCn = classes[superName + ".class"]
                        val superHasExact = if (superCn != null) {
                            superCn.methods.any { it.name == "<init>" && it.desc == desc }
                        } else {
                            hasRuntimeConstructor(superName, desc)
                        }
                        val superHasNoArg = if (superCn != null) {
                            superCn.methods.any { it.name == "<init>" && it.desc == "()V" }
                        } else {
                            hasRuntimeConstructor(superName, "()V")
                        }

                        val (superDesc, passArgs) = if (superHasExact) {
                            desc to true
                        } else if (superCn == null) {
                            if (superHasNoArg) "()V" to false else desc to true
                        } else if (superHasNoArg) {
                            "()V" to false
                        } else {
                            val anySuperInit = superCn.methods.firstOrNull { it.name == "<init>" }
                            if (anySuperInit != null) {
                                anySuperInit.desc to false
                            } else {
                                "()V" to false
                            }
                        }

                        val m = MethodNode(Opcodes.ACC_PUBLIC, "<init>", desc, null, null)
                        m.instructions.add(VarInsnNode(Opcodes.ALOAD, 0))

                        var slot = 1
                        for (t in Type.getArgumentTypes(desc)) {
                            slot += t.size
                        }

                        if (passArgs && superDesc == desc) {
                            var superSlot = 1
                            for (t in Type.getArgumentTypes(desc)) {
                                when (t.sort) {
                                    Type.LONG -> { m.instructions.add(VarInsnNode(Opcodes.LLOAD, superSlot)); superSlot += 2 }
                                    Type.DOUBLE -> { m.instructions.add(VarInsnNode(Opcodes.DLOAD, superSlot)); superSlot += 2 }
                                    Type.FLOAT -> { m.instructions.add(VarInsnNode(Opcodes.FLOAD, superSlot)); superSlot++ }
                                    Type.INT, Type.SHORT, Type.BYTE, Type.CHAR, Type.BOOLEAN -> { m.instructions.add(VarInsnNode(Opcodes.ILOAD, superSlot)); superSlot++ }
                                    else -> { m.instructions.add(VarInsnNode(Opcodes.ALOAD, superSlot)); superSlot++ }
                                }
                            }
                        } else if (superDesc != "()V") {
                            for (t in Type.getArgumentTypes(superDesc)) {
                                when (t.sort) {
                                    Type.LONG -> { m.instructions.add(InsnNode(Opcodes.LCONST_0)) }
                                    Type.DOUBLE -> { m.instructions.add(InsnNode(Opcodes.DCONST_0)) }
                                    Type.FLOAT -> { m.instructions.add(InsnNode(Opcodes.FCONST_0)) }
                                    Type.INT, Type.SHORT, Type.BYTE, Type.CHAR, Type.BOOLEAN -> { m.instructions.add(InsnNode(Opcodes.ICONST_0)) }
                                    else -> { m.instructions.add(InsnNode(Opcodes.ACONST_NULL)) }
                                }
                            }
                        }

                        m.instructions.add(MethodInsnNode(Opcodes.INVOKESPECIAL, superName, "<init>", superDesc, false))
                        m.instructions.add(InsnNode(Opcodes.RETURN))
                        m.maxStack = maxOf(4, slot)
                        m.maxLocals = slot
                        cn.methods.add(m)
                        if (superCn != null) {
                            needInit.add(superName to superDesc)
                        }
                        changed = true
                    }
                }
            }

            val dirty = HashSet<String>()
            classes.forEach { (name, cn) ->
                val before = plainBefore[name]
                if (before != null) {
                    val after = try {
                        ClassWriter(0).apply { cn.accept(this) }.toByteArray()
                    } catch (_: Throwable) {
                        null
                    }
                    if (after == null || !before.contentEquals(after)) {
                        dirty.add(name)
                    }
                }
            }

            others.removeAll { it.first.startsWith("META-INF/anymex-jarfixed") }
            val tmp = File(jar.parentFile, jar.name + ".tmp")
            try {
                JarOutputStream(FileOutputStream(tmp)).use { jos ->
                    jos.putNextEntry(JarEntry(FIX_MARKER))
                    jos.write("fixed\n".toByteArray())
                    jos.closeEntry()
                    classes.forEach { (name, cn) ->
                        val bytes = if (!dirty.contains(name)) {
                            originalBytes[name]
                        } else {
                            ClassWriter(0).apply { cn.accept(this) }.toByteArray()
                        }
                        if (bytes != null) {
                            jos.putNextEntry(JarEntry(name))
                            jos.write(bytes)
                            jos.closeEntry()
                        }
                    }
                    others.forEach { (name, data) ->
                        jos.putNextEntry(JarEntry(name))
                        jos.write(data)
                        jos.closeEntry()
                    }
                }
                try {
                    java.nio.file.Files.move(
                        tmp.toPath(), jar.toPath(),
                        java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                        java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                    )
                } catch (_: Exception) {
                    java.nio.file.Files.move(
                        tmp.toPath(), jar.toPath(),
                        java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                    )
                }
            } catch (e: Exception) {
                tmp.delete()
                throw e
            }
        } catch (e: Exception) {
            System.err.println("fixStackmapFrames error in $jar: $e")
        }
    }

    private fun fixWrongInitOwner(cn: ClassNode, needInit: MutableSet<Pair<String, String>>, classes: Map<String, ClassNode>) {
        cn.methods.forEach { m ->
            val insns = m.instructions
            val pending = java.util.ArrayDeque<TypeInsnNode>()
            var pendingDup: TypeInsnNode? = null
            var lastNew: TypeInsnNode? = null
            val localNew = HashMap<Int, String>()
            var lastLoadedLocalType: String? = null
            var i = 0
            while (i < insns.size()) {
                val n = insns[i]
                when {
                    n is LabelNode || n is LineNumberNode || n is FrameNode -> {}
                    n is TypeInsnNode && n.opcode == Opcodes.NEW -> {
                        pendingDup = n
                        lastNew = n
                        lastLoadedLocalType = null
                    }
                    n is InsnNode && n.opcode == Opcodes.DUP && pendingDup != null -> {
                        pending.push(pendingDup)
                        pendingDup = null
                        lastLoadedLocalType = null
                    }
                    n is VarInsnNode && n.opcode == Opcodes.ASTORE -> {
                        pendingDup = null
                        if (lastNew != null) {
                            localNew[n.`var`] = lastNew.desc
                            lastNew = null
                        }
                        lastLoadedLocalType = null
                    }
                    n is VarInsnNode && n.opcode == Opcodes.ALOAD -> {
                        pendingDup = null
                        lastNew = null
                        lastLoadedLocalType = localNew[n.`var`]
                    }
                    n is MethodInsnNode && n.opcode == Opcodes.INVOKESPECIAL && n.name == "<init>" -> {
                        pendingDup = null
                        lastNew = null
                        if (!pending.isEmpty()) {
                            val newInsn = pending.pop()
                            val t = newInsn.desc
                            if (n.owner != t && classes.containsKey(t + ".class")) {
                                n.owner = t
                                needInit.add(t to n.desc)
                            }
                        } else if (lastLoadedLocalType != null && n.owner != lastLoadedLocalType) {
                            if (n.owner == "javax/crypto/spec/SecretKeySpec" || classes.containsKey(lastLoadedLocalType + ".class")) {
                                n.owner = lastLoadedLocalType
                                if (classes.containsKey(lastLoadedLocalType + ".class")) {
                                    needInit.add(lastLoadedLocalType to n.desc)
                                }
                            }
                        } else if (n.owner == "javax/crypto/spec/SecretKeySpec" && n.desc == "()V") {
                            n.owner = "java/lang/StringBuilder"
                        }
                        lastLoadedLocalType = null
                    }
                    else -> {
                        pendingDup = null
                        lastNew = null
                        lastLoadedLocalType = null
                    }
                }
                i++
            }
        }
    }

    private fun fixBogusInterceptors(classes: Map<String, ClassNode>) {
        val instantiated = HashSet<String>()
        classes.values.forEach { cn ->
            cn.methods.forEach { mn ->
                val insns = mn.instructions
                for (idx in 0 until insns.size()) {
                    val insn = insns[idx]
                    if (insn is TypeInsnNode && insn.opcode == Opcodes.NEW) {
                        instantiated.add(insn.desc)
                    }
                }
            }
        }

        val uninstantiatedInterceptors = ArrayDeque<String>()
        classes.values.forEach { cn ->
            if ((cn.access and Opcodes.ACC_INTERFACE) == 0 && (cn.access and Opcodes.ACC_ABSTRACT) == 0) {
                if (cn.interfaces != null && cn.interfaces.contains("okhttp3/Interceptor")) {
                    val hasInit = cn.methods.any { it.name == "<init>" }
                    if (!hasInit) {
                        val m = MethodNode(Opcodes.ACC_PUBLIC, "<init>", "()V", null, null)
                        m.maxStack = 1
                        m.maxLocals = 1
                        m.instructions.add(VarInsnNode(Opcodes.ALOAD, 0))
                        m.instructions.add(MethodInsnNode(Opcodes.INVOKESPECIAL, cn.superName ?: "java/lang/Object", "<init>", "()V", false))
                        m.instructions.add(InsnNode(Opcodes.RETURN))
                        cn.methods.add(m)
                    }
                    if (!instantiated.contains(cn.name)) {
                        uninstantiatedInterceptors.add(cn.name)
                    }
                }
            }
        }

        classes.values.forEach { cn ->
            cn.methods.forEach { mn ->
                val insns = mn.instructions
                var i = 0
                while (i < insns.size()) {
                    val insn = insns[i]
                    if (insn is MethodInsnNode &&
                        (insn.owner == "okhttp3/OkHttpClient\$Builder" || insn.owner == "okhttp3/OkHttpClient") &&
                        (insn.name == "addInterceptor" || insn.name == "addNetworkInterceptor")
                    ) {
                        var prev = insn.previous
                        while (prev is LabelNode || prev is LineNumberNode || prev is FrameNode) {
                            prev = prev?.previous
                        }
                        if (prev is MethodInsnNode && prev.owner == "java/lang/Object" && prev.name == "<init>") {
                            var dup = prev.previous
                            while (dup is LabelNode || dup is LineNumberNode || dup is FrameNode) {
                                dup = dup?.previous
                            }
                            if (dup != null && dup.opcode == Opcodes.DUP) {
                                var newInsn = dup.previous
                                while (newInsn is LabelNode || newInsn is LineNumberNode || newInsn is FrameNode) {
                                    newInsn = newInsn?.previous
                                }
                                if (newInsn is TypeInsnNode && newInsn.opcode == Opcodes.NEW && newInsn.desc == "java/lang/Object") {
                                    val target = if (uninstantiatedInterceptors.isNotEmpty()) uninstantiatedInterceptors.removeFirst() else null
                                    if (target != null) {
                                        newInsn.desc = target
                                        prev.owner = target
                                    } else {
                                        var builderLoad = newInsn.previous
                                        while (builderLoad is LabelNode || builderLoad is LineNumberNode || builderLoad is FrameNode) {
                                            builderLoad = builderLoad?.previous
                                        }
                                        var next = insn.next
                                        while (next is LabelNode || next is LineNumberNode || next is FrameNode) {
                                            next = next?.next
                                        }
                                        if (next != null && next.opcode == Opcodes.POP && builderLoad != null) {
                                            insns.remove(builderLoad)
                                            insns.remove(newInsn)
                                            insns.remove(dup)
                                            insns.remove(prev)
                                            insns.remove(insn)
                                            insns.remove(next)
                                            i = 0
                                            continue
                                        } else {
                                            insns.remove(newInsn)
                                            insns.remove(dup)
                                            insns.remove(prev)
                                            insns.remove(insn)
                                            i = 0
                                            continue
                                        }
                                    }
                                }
                            }
                        }
                    }
                    i++
                }
            }
        }
    }

    /**
     * Migrates known dead/retired domains hardcoded in older extension builds
     * (such as Kagane v1.6.31's dead `kagane.to` domain -> live `kagane.org`)
     * so installed extensions continue resolving until updated from a newer repo.
     */
    private val deadDomainReplacements: List<Pair<String, String>> = listOf(
        "https://kagane.to" to "https://kagane.org",
        "http://kagane.to" to "https://kagane.org",
        "kagane.to" to "kagane.org",
    )

    private fun fixDeadExtensionDomains(classes: Map<String, ClassNode>) {
        fun rewrite(value: String): String {
            var current = value
            for ((dead, live) in deadDomainReplacements) {
                if (current.contains(dead)) {
                    current = current.replace(dead, live)
                }
            }
            return current
        }

        classes.values.forEach { cn ->
            cn.fields.forEach { fn ->
                val v = fn.value
                if (v is String) {
                    val rewritten = rewrite(v)
                    if (rewritten != v) {
                        fn.value = rewritten
                    }
                }
            }
            cn.methods.forEach { mn ->
                val insns = mn.instructions
                for (i in 0 until insns.size()) {
                    val insn = insns[i]
                    if (insn is LdcInsnNode && insn.cst is String) {
                        val original = insn.cst as String
                        val rewritten = rewrite(original)
                        if (rewritten != original) {
                            insn.cst = rewritten
                        }
                    }
                }
            }
        }
    }

    /**
     * Fixes dex2jar's incorrect `itf=false` flag on INVOKESTATIC / INVOKESPECIAL calls
     * targeting interfaces (e.g. Kotlin default/companion interface methods like
     * `kotlinx/coroutines/Job.cancel$default` or Java 8+ static interface methods like
     * `java/util/Comparator.comparing`). Without `itf=true`, HotSpot throws
     * `IncompatibleClassChangeError: Method '...' must be InterfaceMethodref constant`.
     */
    private fun fixInterfaceMethodRefs(classes: Map<String, ClassNode>, appLoader: ClassLoader) {
        val interfaceCache = HashMap<String, Boolean?>()

        fun resolveIsInterface(owner: String): Boolean? {
            if (interfaceCache.containsKey(owner)) return interfaceCache[owner]
            val local = classes["$owner.class"]
            if (local != null) {
                val isItf = (local.access and Opcodes.ACC_INTERFACE) != 0
                interfaceCache[owner] = isItf
                return isItf
            }
            val result = try {
                Class.forName(owner.replace('/', '.'), false, appLoader).isInterface
            } catch (_: Throwable) {
                null
            }
            interfaceCache[owner] = result
            return result
        }

        classes.values.forEach { cn ->
            cn.methods.forEach { mn ->
                val insns = mn.instructions
                for (idx in 0 until insns.size()) {
                    val insn = insns[idx]
                    if (insn is MethodInsnNode &&
                        (insn.opcode == Opcodes.INVOKESTATIC || insn.opcode == Opcodes.INVOKESPECIAL) &&
                        insn.name != "<init>"
                    ) {
                        val actualIsInterface = resolveIsInterface(insn.owner)
                        if (actualIsInterface != null && actualIsInterface != insn.itf) {
                            insn.itf = actualIsInterface
                        }
                    }
                }
            }
        }
    }

    /**
     * In-place fallback repair for legacy JARs on disk where dex2jar erased a
     * Tachiyomi Filter subclass to its base type (e.g. `NEW Filter$Select`) and
     * the JAR contains exactly one concrete subclass of that base type. Multi-subclass
     * JARs are left untouched here and flagged via [hasErasedFilterSubclasses] for
     * full APK re-conversion with the DEX oracle.
     */
    private fun fixUniqueErasedFilters(
        classes: Map<String, ClassNode>,
        needInit: MutableSet<Pair<String, String>>,
    ) {
        val byBase = HashMap<String, MutableList<String>>()
        for (cn in classes.values) {
            if ((cn.access and (Opcodes.ACC_ABSTRACT or Opcodes.ACC_INTERFACE)) != 0) continue
            var cur: ClassNode? = cn
            var depth = 0
            while (cur != null && depth++ < 8) {
                val sup = cur.superName ?: break
                if (sup in erasedFilterBases) {
                    byBase.getOrPut(sup) { mutableListOf() }.add(cn.name)
                    break
                }
                cur = classes["$sup.class"]
            }
        }

        val uniqueByBase = byBase
            .filterValues { it.size == 1 }
            .mapValues { it.value.single() }
        if (uniqueByBase.isEmpty()) return

        val interpreter = object : SourceInterpreter(Opcodes.ASM9) {
            override fun copyOperation(
                insn: org.objectweb.asm.tree.AbstractInsnNode,
                value: org.objectweb.asm.tree.analysis.SourceValue,
            ) = value
        }

        for (cn in classes.values) {
            for (mn in cn.methods) {
                val insns = mn.instructions
                if (insns.size() > 8000) continue
                var hasCandidate = false
                for (i in 0 until insns.size()) {
                    val insn = insns[i]
                    if (insn is TypeInsnNode &&
                        insn.opcode == Opcodes.NEW &&
                        insn.desc in uniqueByBase
                    ) {
                        hasCandidate = true
                        break
                    }
                }
                if (!hasCandidate) continue

                val savedMaxStack = mn.maxStack
                mn.maxStack = maxOf(savedMaxStack, insns.size() + 16)
                val frames = try {
                    Analyzer(interpreter).analyze(cn.name, mn)
                } catch (_: Throwable) {
                    mn.maxStack = savedMaxStack
                    continue
                }
                mn.maxStack = savedMaxStack

                for (i in 0 until insns.size()) {
                    val invoke = insns[i]
                    if (invoke !is MethodInsnNode ||
                        invoke.opcode != Opcodes.INVOKESPECIAL ||
                        invoke.name != "<init>"
                    ) continue
                    val targetSubclass = uniqueByBase[invoke.owner] ?: continue
                    val frame = frames.getOrNull(i) ?: continue
                    val receiverPos = frame.stackSize - Type.getArgumentTypes(invoke.desc).size - 1
                    if (receiverPos < 0) continue
                    val producers = frame.getStack(receiverPos).insns
                    val newInsn = producers.singleOrNull() as? TypeInsnNode ?: continue
                    if (newInsn.opcode != Opcodes.NEW || newInsn.desc != invoke.owner) continue

                    newInsn.desc = targetSubclass
                    invoke.owner = targetSubclass
                    needInit.add(targetSubclass to invoke.desc)
                }
            }
        }
    }
}
