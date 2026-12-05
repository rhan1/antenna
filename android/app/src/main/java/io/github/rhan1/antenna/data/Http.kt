package io.github.rhan1.antenna.data

import java.net.Proxy
import java.util.concurrent.TimeUnit
import okhttp3.OkHttpClient

object Http {
    val client: OkHttpClient = OkHttpClient.Builder().proxy(Proxy.NO_PROXY)
        .connectTimeout(60, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS).writeTimeout(60, TimeUnit.SECONDS)
        .addInterceptor { chain -> chain.proceed(chain.request().newBuilder().header("User-Agent", "Antenna/1.0 (Android)").build()) }.build()
}
