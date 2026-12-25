package io.github.rhan1.antenna.ui.design
class PlayerViewReleaseTest {
    @org.junit.Test fun everyPlayerViewDetachesOnRelease() {
        val checked = java.io.File("src/main").walk().filter { it.extension == "kt" }.sumOf { file ->
            val source = file.readText().replace(Regex("""//[^\n]*|/\*[\s\S]*?\*/|\s"""), "")
            source.split("AndroidView(").drop(1).count { body ->
                var depth = 1
                val call = body.takeWhile { if (it == '(') depth++; it != ')' || --depth > 0 }
                if ("PlayerView(" in call) check("onRelease={it.player=null}" in call) { "Missing PlayerView release in $file" }
                "PlayerView(" in call
            }
        }
        check(checked >= 3) { "Found only $checked PlayerViews" }
    }

    @org.junit.Test fun wallKeepsTheScreenOn() {
        val wall = java.io.File("src/main/java/io/github/rhan1/antenna/ui/design/BatmanWall.kt").readText()
        check("keepScreenOn = true" in wall.substringAfter("PlayerView(context).apply {").substringBefore("subtitleView")) { "The tablet goes dark on the wall" }
    }
}
