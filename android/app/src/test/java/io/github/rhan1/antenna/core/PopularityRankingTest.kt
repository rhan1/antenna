package io.github.rhan1.antenna.core

import org.junit.Assert.assertEquals
import org.junit.Test

class PopularityRankingTest {
    @Test fun ranksFixturesByCuratedScoreAndName() {
        val result = PopularityRanking.rank(fixtureCatalog().channels, context = PopularityContext(popular = PopularityCatalog.parse(fixture("popular")), nowMillis = 0))
        assertEquals(listOf("Station2.us@main", "Station1.us@extra", "Station1.us@main", "Adult.us@main", "Station3.us@main", "Station4.us@main", "Station5.us@main", "Station6.us@main", "Station7.us@main", "Station8.us@main"), result.map { it.id })
    }
}
