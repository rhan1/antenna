package io.github.rhan1.antenna.core

/** Session-only launch policy. A temporary picture must never become the saved last channel. */
class LaunchResolver(val targetId: String) {
    companion object {
        fun targetId(extra: String?, lastChannelId: String?): String =
            extra ?: lastChannelId ?: Seed.FIRST_LAUNCH_CHANNEL_ID
    }

    data class Selection(val channel: Channel, val provisional: Boolean)
    data class Resolution(val targetId: String, val resolved: Boolean, val provisionalId: String?)

    var selection: Selection? = null
        private set
    var resolution: Resolution? = null
        private set
    private var provisionalId: String? = null
    private var userSelected = false

    fun update(fullCatalogReady: Boolean, channel: (String) -> Channel?): Selection? {
        if (resolution != null) return null
        val target = channel(targetId)
        if (target != null || fullCatalogReady) {
            resolution = Resolution(targetId, target != null, provisionalId)
            if (userSelected) return null
            return Selection(target ?: channel(Seed.FIRST_LAUNCH_CHANNEL_ID) ?: Seed.channels.first(), false)
                .also { selection = it }
        }
        if (userSelected || selection != null) return null
        val provisional = Seed.channels.first()
        provisionalId = provisional.id
        return Selection(provisional, true).also { selection = it }
    }

    fun choose(channel: Channel) {
        userSelected = true
        selection = Selection(channel, false)
    }

    fun shouldRecordPlaying(channelId: String): Boolean =
        selection?.let { !it.provisional && it.channel.id == channelId } == true
}
