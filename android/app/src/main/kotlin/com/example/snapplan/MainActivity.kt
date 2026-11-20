package com.example.snapplan

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.webkit.MimeTypeMap
import com.kasem.receive_sharing_intent.ReceiveSharingIntentPlugin
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private var paddleOcrChannel: MethodChannel? = null

    override fun provideFlutterEngine(context: Context): FlutterEngine =
        FlutterEngine(context, flutterEngineFlags.toTypedArray()).apply {
            // The share extension uses this plugin on iOS. Android keeps its
            // existing image inbox as the single reader of incoming intents.
            plugins.remove(ReceiveSharingIntentPlugin::class.java)
        }

    override fun shouldDestroyEngineWithHost(): Boolean = true

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "snapplan/shared_images")
        ImageInbox.connect(channel)
        paddleOcrChannel = PaddleOCRChannel.connect(
            applicationContext, flutterEngine.dartExecutor.binaryMessenger,
        )
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        paddleOcrChannel?.setMethodCallHandler(null)
        paddleOcrChannel = null
        ImageInbox.disconnect()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) {
            ImageInbox.receive(applicationContext, intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        ImageInbox.receive(applicationContext, intent)
    }
}

private object ImageInbox {
    private val copies = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val pending = mutableListOf<Map<String, String>>()
    private var channel: MethodChannel? = null

    fun connect(newChannel: MethodChannel) {
        channel = newChannel
        newChannel.setMethodCallHandler { call, result ->
            if (call.method == "takePending") {
                result.success(pending.toList())
                pending.clear()
            } else {
                result.notImplemented()
            }
        }
    }

    fun disconnect() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    @Suppress("DEPRECATION")
    fun receive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_SEND || intent.type?.startsWith("image/") != true) return
        val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM) ?: intent.clipData?.let {
            if (it.itemCount > 0) it.getItemAt(0).uri else null
        }
        copies.execute {
            val message = try {
                require(uri != null && uri.scheme == "content")
                val provider = context.packageManager.resolveContentProvider(uri.authority ?: "", 0)
                require(provider?.applicationInfo?.uid != context.applicationInfo.uid)
                val resolver = context.contentResolver
                val mime = resolver.getType(uri) ?: intent.type
                require(mime?.startsWith("image/") == true)
                val ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(mime) ?: "img"
                val dir = File(context.cacheDir, "shared-images")
                dir.mkdirs()
                val file = File.createTempFile("share-", ".$ext", dir)
                try {
                    val input = resolver.openInputStream(uri) ?: throw IOException()
                    input.use { source -> file.outputStream().use { source.copyTo(it) } }
                } catch (error: Exception) {
                    file.delete()
                    throw error
                }
                mapOf("path" to file.absolutePath)
            } catch (_: Exception) {
                mapOf("error" to "無法讀取分享的圖片，請從相簿重新選取。")
            }
            main.post {
                pending.add(message)
                channel?.invokeMethod("available", null)
            }
        }
    }
}
