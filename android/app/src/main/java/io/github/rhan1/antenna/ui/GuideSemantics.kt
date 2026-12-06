package io.github.rhan1.antenna.ui

import androidx.compose.ui.semantics.SemanticsPropertyKey
import androidx.compose.ui.semantics.SemanticsPropertyReceiver

val ChannelCountry = SemanticsPropertyKey<String>("ChannelCountry")
var SemanticsPropertyReceiver.channelCountry by ChannelCountry
