package app.hub.personal

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine

/// What this edition has on top of the rest: the AirPods controls. The other half is in src/noairpods.
fun extraParts(context: Context, engine: FlutterEngine): List<EnginePart> = listOf(AirPodsPlugin(context, engine))
