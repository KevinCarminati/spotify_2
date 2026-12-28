package local.spotify2.spotify2_celular

import android.content.ContentValues
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.view.WindowManager
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// AudioServiceActivity: necessária para o audio_service (tocar em segundo plano)
class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app/aparelho").setMethodCallHandler { call, result ->
            when (call.method) {
                "telaAcesa" -> {
                    val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                    if (call.arguments == true) window.addFlags(flag) else window.clearFlags(flag)
                    result.success(null)
                }
                "salvarImagem" -> {
                    val name = call.argument<String>("nome")!!
                    val png = call.argument<ByteArray>("png")!!
                    // fora da thread da tela: gravar pode demorar
                    Thread {
                        val done = runCatching { saveImage(name, png) }
                        runOnUiThread { done.fold({ result.success(it) }, { result.error("imagem", it.message, null) }) }
                    }.start()
                }
                "nome" -> result.success(Build.MODEL)
                else -> result.notImplemented()
            }
        }
    }

    /** Põe a imagem na galeria. Do Android 10 em diante não precisa de permissão; antes, devolve false. */
    private fun saveImage(name: String, png: ByteArray): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
            put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Gambify")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("a galeria não aceitou a imagem")
        try {
            contentResolver.openOutputStream(uri)!!.use { it.write(png) }
            contentResolver.update(uri, ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            contentResolver.delete(uri, null, null) // não deixa uma imagem vazia
            throw e
        }
        return true
    }
}
