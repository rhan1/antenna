package io.github.rhan1.antenna.ui.design

import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.DataInputStream

/** Verifies the compiled Player composable detaches its PlayerView from ExoPlayer on release (tablet-27). */
class PlayerReleaseTest {
    private val fiveArgAndroidView =
        "(Lkotlin/jvm/functions/Function1;Landroidx/compose/ui/Modifier;Lkotlin/jvm/functions/Function1;Lkotlin/jvm/functions/Function1;Lkotlin/jvm/functions/Function1;Landroidx/compose/runtime/Composer;II)V"

    @Test fun wallPlayerViewKeepsScreenOn() {
        val wall = Class.forName("io.github.rhan1.antenna.ui.design.BatmanWallKt")
        val info = wall.getResourceAsStream("BatmanWallKt.class")!!.use { parseClass(it.readBytes()) }
        assertTrue("Wall tiles must set PlayerView.keepScreenOn to true", info.keepsScreenOn)
    }

    @Test fun wallPlayerViewReleasesPlayerOnDispose() {
        assertReleasesPlayerView(Class.forName("io.github.rhan1.antenna.ui.design.BatmanWallKt"))
    }

    @Test fun singlePlayerViewReleasesPlayerOnDispose() {
        assertReleasesPlayerView(Class.forName("io.github.rhan1.antenna.ui.design.PlayerKt"))
    }

    @Test fun pipPlayerViewReleasesPlayerOnDispose() {
        assertReleasesPlayerView(Class.forName("io.github.rhan1.antenna.MainActivityKt"))
    }

    private fun assertReleasesPlayerView(clazz: Class<*>) {
        val stream = clazz.getResourceAsStream("${clazz.simpleName}.class")
            ?: error("Class bytes not found for ${clazz.name}")
        val info = stream.use { parseClass(it.readBytes()) }
        assertTrue(
            "${clazz.simpleName} must call AndroidView with onRelease; found: ${info.androidViewDescriptors}",
            fiveArgAndroidView in info.androidViewDescriptors,
        )
        assertTrue(
            "${clazz.simpleName} must supply an onRelease lambda that sets PlayerView.player = null",
            info.hasPlayerViewNullRelease,
        )
    }

    private data class ClassInfo(
        val androidViewDescriptors: List<String>,
        val hasPlayerViewNullRelease: Boolean,
        val keepsScreenOn: Boolean,
    )

    private fun parseClass(bytes: ByteArray): ClassInfo {
        val input = DataInputStream(ByteArrayInputStream(bytes))
        assertEquals(0xCAFEBABE.toInt(), input.readInt())
        input.readUnsignedShort() // minor
        input.readUnsignedShort() // major
        val cpCount = input.readUnsignedShort()
        val utf8 = arrayOfNulls<String>(cpCount)
        val classNameIndex = IntArray(cpCount)
        val nameAndType = arrayOfNulls<Pair<Int, Int>>(cpCount)
        val methodRef = arrayOfNulls<Pair<Int, Int>>(cpCount)
        var i = 1
        while (i < cpCount) {
            when (val tag = input.readUnsignedByte()) {
                1 -> utf8[i] = input.readUTF()
                3, 4 -> input.readInt()
                5, 6 -> { input.readLong(); i++ }
                7 -> classNameIndex[i] = input.readUnsignedShort()
                8, 16, 19, 20 -> input.readUnsignedShort()
                9, 10, 11 -> methodRef[i] = input.readUnsignedShort() to input.readUnsignedShort()
                12 -> nameAndType[i] = input.readUnsignedShort() to input.readUnsignedShort()
                15 -> { input.readUnsignedByte(); input.readUnsignedShort() }
                17, 18 -> { input.readUnsignedShort(); input.readUnsignedShort() }
                else -> error("Unsupported constant pool tag $tag")
            }
            i++
        }
        fun methodTarget(index: Int): Triple<String, String, String>? {
            val (cls, nt) = methodRef.getOrNull(index) ?: return null
            val owner = utf8[classNameIndex[cls]] ?: return null
            val (nameIdx, descIdx) = nameAndType[nt] ?: return null
            return Triple(owner, utf8[nameIdx] ?: return null, utf8[descIdx] ?: return null)
        }
        input.readUnsignedShort() // access
        input.readUnsignedShort() // this
        input.readUnsignedShort() // super
        val interfaces = input.readUnsignedShort()
        repeat(interfaces) { input.readUnsignedShort() }
        fun skipAttributes() {
            val count = input.readUnsignedShort()
            repeat(count) {
                input.readUnsignedShort()
                val len = input.readInt()
                input.skipBytes(len)
            }
        }
        repeat(input.readUnsignedShort()) { // fields
            input.readUnsignedShort(); input.readUnsignedShort(); input.readUnsignedShort()
            skipAttributes()
        }
        val androidViews = mutableListOf<String>()
        var hasNullRelease = false
        var keepsScreenOn = false
        repeat(input.readUnsignedShort()) { // methods
            input.readUnsignedShort() // access
            input.readUnsignedShort() // name
            val methodDesc = utf8[input.readUnsignedShort()].orEmpty()
            val attrCount = input.readUnsignedShort()
            repeat(attrCount) {
                val attrName = utf8[input.readUnsignedShort()]
                val attrLen = input.readInt()
                if (attrName != "Code") {
                    input.skipBytes(attrLen)
                } else {
                    val codeAttr = ByteArray(attrLen)
                    input.readFully(codeAttr)
                    val ci = DataInputStream(ByteArrayInputStream(codeAttr))
                    ci.readUnsignedShort() // max stack
                    ci.readUnsignedShort() // max locals
                    val codeLen = ci.readInt()
                    val code = ByteArray(codeLen)
                    ci.readFully(code)
                    scanCode(
                        code = code,
                        methodDesc = methodDesc,
                        resolve = ::methodTarget,
                        onAndroidView = { androidViews += it },
                        onNullSetPlayer = { hasNullRelease = true },
                        onKeepScreenOn = { keepsScreenOn = true },
                    )
                }
            }
        }
        return ClassInfo(androidViews, hasNullRelease, keepsScreenOn)
    }

    private fun scanCode(
        code: ByteArray,
        methodDesc: String,
        resolve: (Int) -> Triple<String, String, String>?,
        onAndroidView: (String) -> Unit,
        onNullSetPlayer: () -> Unit,
        onKeepScreenOn: () -> Unit,
    ) {
        val isPlayerViewLambda = methodDesc == "(Landroidx/media3/ui/PlayerView;)Lkotlin/Unit;"
        var pc = 0
        var prevOpcode = -1
        while (pc < code.size) {
            val op = code[pc].toInt() and 0xFF
            if (op == 0xB8 && pc + 2 < code.size) { // invokestatic
                val idx = ((code[pc + 1].toInt() and 0xFF) shl 8) or (code[pc + 2].toInt() and 0xFF)
                val target = resolve(idx)
                if (target != null && target.first == "androidx/compose/ui/viewinterop/AndroidView_androidKt" && target.second == "AndroidView") {
                    onAndroidView(target.third)
                }
            } else if (op == 0xB6 && pc + 2 < code.size && prevOpcode == 0x04) { // iconst_1 + invokevirtual
                val idx = ((code[pc + 1].toInt() and 0xFF) shl 8) or (code[pc + 2].toInt() and 0xFF)
                if (resolve(idx) == Triple("androidx/media3/ui/PlayerView", "setKeepScreenOn", "(Z)V")) onKeepScreenOn()
            } else if (op == 0xB6 && pc + 2 < code.size && isPlayerViewLambda && prevOpcode == 0x01) { // aconst_null + invokevirtual
                val idx = ((code[pc + 1].toInt() and 0xFF) shl 8) or (code[pc + 2].toInt() and 0xFF)
                val target = resolve(idx)
                if (target != null && target.first == "androidx/media3/ui/PlayerView" && target.second == "setPlayer" && target.third == "(Landroidx/media3/common/Player;)V") {
                    onNullSetPlayer()
                }
            }
            prevOpcode = op
            pc += instructionLength(code, pc, op)
        }
    }

    private fun instructionLength(code: ByteArray, pc: Int, op: Int): Int = when (op) {
        0x10, 0x12, 0x15, 0x16, 0x17, 0x18, 0x19, 0x36, 0x37, 0x38, 0x39, 0x3A, 0xA9, 0xBC -> 2
        0x11, 0x13, 0x14, 0x84, 0x99, 0x9A, 0x9B, 0x9C, 0x9D, 0x9E, 0x9F, 0xA0, 0xA1, 0xA2, 0xA3,
        0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xBB, 0xBD, 0xC0,
        0xC1, 0xC6, 0xC7 -> 3
        0xC5 -> 4
        0xB9, 0xBA, 0xC8, 0xC9 -> 5
        0xC4 -> if ((code[pc + 1].toInt() and 0xFF) == 0x84) 6 else 4 // wide
        0xAA -> { // tableswitch
            val pad = (4 - ((pc + 1) and 3)) and 3
            val base = pc + 1 + pad
            val low = readInt(code, base + 4)
            val high = readInt(code, base + 8)
            1 + pad + 12 + (high - low + 1) * 4
        }
        0xAB -> { // lookupswitch
            val pad = (4 - ((pc + 1) and 3)) and 3
            val base = pc + 1 + pad
            val npairs = readInt(code, base + 4)
            1 + pad + 8 + npairs * 8
        }
        else -> 1
    }

    private fun readInt(code: ByteArray, offset: Int): Int =
        ((code[offset].toInt() and 0xFF) shl 24) or
            ((code[offset + 1].toInt() and 0xFF) shl 16) or
            ((code[offset + 2].toInt() and 0xFF) shl 8) or
            (code[offset + 3].toInt() and 0xFF)
}
