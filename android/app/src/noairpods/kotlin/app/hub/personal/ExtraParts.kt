package app.hub.personal

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine

/// An edition without src/airpods (see lib/core/build_switches.dart) has nothing extra.
@Suppress("UNUSED_PARAMETER")
fun extraParts(context: Context, engine: FlutterEngine): List<EnginePart> = emptyList()
