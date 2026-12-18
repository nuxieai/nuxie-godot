package ai.nuxie.godot

import ai.nuxie.nux.bridge.NuxBridgeWire
import ai.nuxie.nux.bridge.NuxStandaloneBridgeCore
import android.app.Activity
import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Thin zero-cloud standalone Nux bridge for Godot Android players, delegating wire
 * codecs and session lifecycle to the shared [NuxStandaloneBridgeCore].
 */
internal class GodotNuxStandaloneBridge(
  private val applicationContext: Context,
  private val scope: CoroutineScope,
  private val activityProvider: () -> Activity?,
  private val emitMessage: (String) -> Unit,
) {
  internal val core = NuxStandaloneBridgeCore(
    contextProvider = { applicationContext },
    activityProvider = activityProvider,
    eventSink = { event ->
      if (!scope.isActive) return@NuxStandaloneBridgeCore false
      val json = event.toEnvelopeJson(encodeTemporalAsString = true)
      scope.launch { emitMessage(json) }
      true
    },
    trackHandlerGeneration = true,
  )

  suspend fun preload(sourceJson: String) = core.preload(sourceJson)

  fun present(startPayloadJson: String) = core.present(startPayloadJson)

  fun updateResources(sessionId: String, resourcesJson: String) =
    core.updateResources(sessionId, resourcesJson)

  fun setColorScheme(sessionId: String, colorScheme: String) =
    core.setColorScheme(sessionId, colorScheme)

  fun updateHandlers(sessionId: String, handlersJson: String) =
    core.updateHandlers(sessionId, handlersJson)

  suspend fun dismiss(sessionId: String, reason: String?) =
    core.dismiss(sessionId, reason)

  fun completeExternCall(requestId: String, resultJson: String) =
    core.completeExternCall(requestId, resultJson)

  fun completeStoreProduct(requestId: String, responseJson: String) =
    core.completeStoreProduct(requestId, responseJson)

  fun completeStoreHas(requestId: String, responseJson: String) =
    core.completeStoreHas(requestId, responseJson)

  fun completeStoreStatus(requestId: String, status: String) =
    core.completeStoreStatus(requestId, status)

  fun cancelAll(reason: String) = core.cancelAll(reason)

  companion object {
    fun errorCodeAndMessage(error: Throwable): Pair<String, String> =
      NuxBridgeWire.errorCodeAndMessage(error)
  }
}
