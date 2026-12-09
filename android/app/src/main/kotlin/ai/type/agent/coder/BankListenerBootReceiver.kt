package ai.type.agent.coder

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * Tự động đánh thức lại dịch vụ lắng nghe thông báo Vietcombank và xả hàng đợi retry
 * sau khi điện thoại khởi động lại, sau khi cập nhật APK hoặc khi app bị vuốt khỏi đa nhiệm.
 */
class BankListenerBootReceiver : BroadcastReceiver() {

    companion object {
        private const val TAG = "BankListenerBootRcv"
        const val ACTION_RESTART_KEEPALIVE = "ai.type.agent.coder.action.RESTART_KEEPALIVE"
    }

    override fun onReceive(context: Context?, intent: Intent?) {
        val appCtx = context?.applicationContext ?: return
        val action = intent?.action ?: return
        Log.i(TAG, "Received action=$action")

        if (!BankNotificationListenerService.isEnabled(appCtx)) {
            BankListenerKeepAliveService.stop(appCtx)
            return
        }
        if (!BankNotificationListenerService.isPermissionGranted(appCtx)) {
            return
        }

        BankNotificationListenerService.requestServiceRebind(appCtx)
        BankListenerKeepAliveService.syncState(appCtx)
        BankNotificationListenerService.flushPendingQueueAsync(appCtx)
    }
}
