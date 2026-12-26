package com.malpern.churn.tv

import android.app.Application
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.memory.MemoryCache
import coil3.network.okhttp.OkHttpNetworkFetcherFactory
import coil3.request.allowRgb565

class ChurnApp : Application(), SingletonImageLoader.Factory {
    val http by lazy { ChurnHttp() }

    override fun newImageLoader(context: PlatformContext): ImageLoader =
        // The oldest stick has 1.5 GB for everything, so pictures get a small share of it.
        ImageLoader.Builder(context).allowRgb565(true)
            .components { add(OkHttpNetworkFetcherFactory(callFactory = { http.client })) }
            .memoryCache { MemoryCache.Builder().maxSizePercent(context, 0.15).build() }.build()
}
