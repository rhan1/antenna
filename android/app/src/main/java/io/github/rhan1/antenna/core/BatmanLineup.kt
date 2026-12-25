package io.github.rhan1.antenna.core

data class BatmanLineupEntry(val id: String, val region: String, val language: String)
data class BatmanSlot(val index: Int, val id: String, val region: String, val language: String, val isOverride: Boolean)
data class BatmanCountry(val name: String, val channels: List<Pair<String, String>>)
data class BatmanResolution(val slots: List<BatmanSlot>, val skipped: List<String>)

object BatmanLineup {
    const val CORE_COUNT = 20
    val countries = listOf(
        BatmanCountry("United States", listOf("CNNInternational.us@NorthAmerica" to "en", "CNNInternational.us@Europe" to "en", "NBCNewsNOW.us@SD" to "en", "CBSNews247.us@SD" to "en")),
        BatmanCountry("Mexico", listOf("ImagenTV.mx@SD" to "es", "MilenioTelevision.mx@SD" to "es")),
        BatmanCountry("Brazil", listOf("RecordNews.br@SD" to "pt")),
        BatmanCountry("United Kingdom", listOf("BBCNews.uk@NorthAmerica" to "en", "SkyNews.ie@SD" to "en")),
        BatmanCountry("France", listOf("France24.fr@English" to "en", "France24.fr@French" to "fr", "Franceinfo.fr@SD" to "fr", "BFMTV.fr@SD" to "fr")),
        BatmanCountry("Germany", listOf("tagesschau24.de@SD" to "de", "DW.de@English" to "en")),
        BatmanCountry("Russia", listOf("RT.ru@HD" to "en", "RT.ru@SD" to "en", "360News.ru@SD" to "ru")),
        BatmanCountry("Ukraine", listOf("Channel24.ua@SD" to "uk")),
        BatmanCountry("Qatar", listOf("AlJazeera.qa@Arabic" to "ar", "AlJazeera.qa@English" to "en", "AlJazeeraMubasher.qa@SD" to "ar")),
        BatmanCountry("Saudi Arabia", listOf("AlEkhbariya.sa@SD" to "ar", "AlHadath.sa@SD" to "ar", "Alarabiya.ae@SD" to "ar")),
        BatmanCountry("Israel", listOf("i24NEWSEnglishWorld.il@SD" to "en", "Kan11.il@SD" to "he")),
        BatmanCountry("Turkey", listOf("TRTHaber.tr@SD" to "tr", "NTV.tr@SD" to "tr")),
        BatmanCountry("Iran", listOf("PressTV.ir@SD" to "en")),
        BatmanCountry("South Africa", listOf("LN24SA.za@SD" to "en", "SABCNews.za@SD" to "en")),
        BatmanCountry("Egypt", listOf("AlGhadTV.eg@SD" to "ar", "MBCMasr.eg@SD" to "ar")),
        BatmanCountry("China", listOf("CGTN.cn@SD" to "en")),
        BatmanCountry("Japan", listOf("NHKWorldJapan.jp@HD" to "en", "NHKWorldJapan.jp@SD" to "en")),
        BatmanCountry("India", listOf("IndiaToday.in@SD" to "en", "NDTV24x7.in@SD" to "en", "AajTak.in@HD" to "hi")),
        BatmanCountry("Singapore", listOf("CNAInternational.sg@SD" to "en", "CNA.sg@SD" to "en")),
        BatmanCountry("Australia", listOf("ABCNews.au@Sydney" to "en")),
        BatmanCountry("South Korea", listOf("ArirangTV.kr@HD" to "en")),
        BatmanCountry("Nigeria", listOf("NewsCentral.ng@SD" to "en", "LN247.ng@SD" to "en")),
        BatmanCountry("Indonesia", listOf("CNNIndonesia.id@SD" to "id")),
        BatmanCountry("Spain", listOf("24Horas.es@SD" to "es")),
        BatmanCountry("Kenya", listOf("K24.ke@SD" to "en")),
        BatmanCountry("Italy", listOf("RaiNews24.it@HD" to "it", "TGCom24.it@SD" to "it")),
    )
    val regions = countries.map { it.name }
    val coreCountries = regions.take(CORE_COUNT)
    val extraCountries = regions.drop(CORE_COUNT)
    val defaultEntries = countries.flatMap { country -> country.channels.map { BatmanLineupEntry(it.first, country.name, it.second) } }
    fun sameChannel(a: String, b: String) = a.substringBefore('@') == b.substringBefore('@')
    /** Excludes every listing of the channels on the wall, but only the failed listings themselves (as on the Mac). */
    fun replacementEntries(region: String, excluding: List<String>, failed: Set<String> = emptySet()): List<BatmanLineupEntry> {
        fun excluded(entry: BatmanLineupEntry) = excluding.any { sameChannel(it, entry.id) }
        val shown = defaultEntries.filter(::excluded).map { it.region }.toSet()
        val others = defaultEntries.filter { it.region != region }
        return (defaultEntries.filter { it.region == region } + others.filter { it.region !in shown } + others.filter { it.region in shown }).filterNot { it.id in failed || excluded(it) }
    }
    fun resolve(count: Int, entries: List<BatmanLineupEntry> = defaultEntries, overrides: Map<Int, String> = emptyMap(),
                isPlayable: (String) -> Boolean, regionFor: (String) -> String? = { null }, languageFor: (String) -> String? = { null }): BatmanResolution {
        if (count <= 0) return BatmanResolution(emptyList(), emptyList())
        val skipped = mutableListOf<String>(); val validOverrides = mutableMapOf<Int, String>(); val used = mutableSetOf<String>()
        fun key(id: String) = id.substringBefore('@')
        for (index in overrides.keys.sorted().filter { it >= 0 && it < count }) {
            val id = overrides.getValue(index)
            if (key(id) in used) continue
            validOverrides[index] = id; used.add(key(id))
        }
        val picked = used.toSet()
        val grouped = regions.map { region -> entries.filter { it.region == region } }
        val positions = IntArray(regions.size); var regionIndex = 0
        val slots = mutableListOf<BatmanSlot>()
        while (slots.size < count) {
            val index = slots.size; val id = validOverrides[index]
            if (id != null) {
                val language = entries.firstOrNull { it.id == id }?.language ?: languageFor(id) ?: ""
                slots.add(BatmanSlot(index, id, regionFor(id) ?: "Custom", language, true))
                regionIndex = (regionIndex + 1) % regions.size
                continue
            }
            var found: BatmanLineupEntry? = null
            fun take(current: Int) {
                while (found == null && positions[current] < grouped[current].size) {
                    val entry = grouped[current][positions[current]++]
                    if (key(entry.id) in used) continue
                    if (!isPlayable(entry.id)) { skipped.add(entry.id); continue }
                    found = entry; used.add(key(entry.id))
                }
            }
            for (ignored in regions.indices) {
                val current = regionIndex; regionIndex = (regionIndex + 1) % regions.size
                take(current)
                // The country's only channel was picked for another tile: a spare country fills this one, so nobody moves up.
                if (found == null && grouped[current].any { key(it.id) in picked }) for (spare in count until regions.size) take(spare)
                if (found != null) break
            }
            val entry = found ?: break
            slots.add(BatmanSlot(index, entry.id, entry.region, entry.language, false))
        }
        return BatmanResolution(slots, skipped)
    }
}
