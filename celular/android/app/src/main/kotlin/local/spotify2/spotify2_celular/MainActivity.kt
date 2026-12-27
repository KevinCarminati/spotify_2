package local.spotify2.spotify2_celular

import android.os.Build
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
                "nome" -> result.success(Build.MODEL)
                else -> result.notImplemented()
            }
        }
    }
}
