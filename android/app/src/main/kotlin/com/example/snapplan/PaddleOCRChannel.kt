package com.example.snapplan

import android.content.Context
import android.graphics.ImageDecoder
import android.os.Build
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import com.paddle.ocr.EngineConfig
import com.paddle.ocr.PaddleOCR
import com.paddle.ocr.PaddleOCRConfig
import com.paddle.ocr.model.OCRError
import com.paddle.ocr.util.OpenCVUtils
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

internal object PaddleOCRChannel {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val mutex = Mutex()
    private var engine: PaddleOCR? = null

    fun connect(context: Context, messenger: BinaryMessenger): MethodChannel {
        val channel = MethodChannel(messenger, "snapplan/paddle_ocr")
        channel.setMethodCallHandler { call, result ->
            if (call.method != "recognize") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val path = call.arguments as? String
            if (path.isNullOrEmpty()) {
                result.error("invalid_arguments", "Expected an image path", null)
                return@setMethodCallHandler
            }
            scope.launch {
                try {
                    result.success(recognize(context, File(path)))
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    result.error("paddle_ocr_failed", error.message, error.cause?.message)
                } catch (error: LinkageError) {
                    result.error("paddle_ocr_failed", error.message, null)
                }
            }
        }
        return channel
    }

    private suspend fun recognize(context: Context, image: File): Map<String, Any> =
        withContext(Dispatchers.IO) {
            mutex.withLock {
                val bytes = image.readBytes()
                val cached = engine
                val ocr = cached ?: loadEngine(context).also { engine = it }
                val run = try {
                    ocr.recognize(bytes)
                } catch (error: OCRError.InvalidImage) {
                    // OpenCV does not decode all the image formats supported by Android.
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) throw error
                    val bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(image)) { decoder, _, _ ->
                        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    }
                    try {
                        ocr.recognize(bitmap)
                    } finally {
                        bitmap.recycle()
                    }
                }
                val lines = run.results.filter { it.text.isNotBlank() }.map { line ->
                    val points = line.box.points
                    mapOf(
                        "text" to line.text,
                        "bounds" to listOf(
                            points.minOf { it.x }, points.minOf { it.y },
                            points.maxOf { it.x }, points.maxOf { it.y },
                        ),
                    )
                }
                mapOf(
                    "lines" to lines,
                    "loadMs" to if (cached == null) ocr.coldLoadTimeMs else 0L,
                    "ocrMs" to run.totalTimeMs,
                    "cropMs" to run.cropMs,
                    "overheadMs" to run.pipelineOverheadMs,
                    "detection" to mapOf(
                        "totalMs" to run.detectionTimeMs,
                        "preprocessMs" to run.detPreprocessMs,
                        "inferenceMs" to run.detInferenceMs,
                        "postprocessMs" to run.detPostprocessMs,
                    ),
                    "recognition" to mapOf(
                        "totalMs" to run.recognitionTimeMs,
                        "preprocessMs" to run.recPreprocessMs,
                        "inferenceMs" to run.recInferenceMs,
                        "postprocessMs" to run.recPostprocessMs,
                    ),
                    "detectorSize" to run.detInputShape.takeLast(2).asReversed().joinToString("×"),
                )
            }
        }

    private suspend fun loadEngine(context: Context): PaddleOCR {
        synchronized(OpenCVUtils) {
            check(OpenCVUtils.init(context)) { "OpenCV could not be loaded" }
        }
        val flutter = FlutterInjector.instance().flutterLoader()
        fun asset(name: String) = flutter.getLookupKeyForAsset("assets/paddle_ocr/small/$name")
        return PaddleOCR.create(
            context = context,
            config = PaddleOCRConfig(),
            engineConfig = EngineConfig(numThreads = 2),
            detModelAssetPath = asset("det/inference.onnx"),
            recModelAssetPath = asset("rec/inference.onnx"),
            recConfigAssetPath = asset("rec/inference.yml"),
        )
    }
}
