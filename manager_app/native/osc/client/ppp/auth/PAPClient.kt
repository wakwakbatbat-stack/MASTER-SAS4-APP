package kittoku.osc.client.ppp.auth

import kittoku.osc.ControlMessage
import kittoku.osc.Result
import kittoku.osc.SharedBridge
import kittoku.osc.Where
import kittoku.osc.unit.ppp.auth.PAPAuthenticateRequest
import kittoku.osc.unit.ppp.auth.PAPFrame
import kittoku.osc.unit.ppp.auth.PAP_CODE_AUTHENTICATE_ACK
import kittoku.osc.unit.ppp.auth.PAP_CODE_AUTHENTICATE_NAK
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch


internal class PAPClient(private val bridge: SharedBridge) {
    internal val mailbox = Channel<PAPFrame>(Channel.BUFFERED)
    private var jobAuth: Job? = null

    internal fun launchJobAuth() {
        jobAuth = bridge.service.scope.launch(bridge.handler) {
            val currentID = bridge.allocateNewFrameID()

            sendPAPRequest(currentID)

            while (isActive) {
                val received = mailbox.receive()

                // RouterOS 6 بيرد على PAP بـ id=0 بدل رقم الطلب — فيه طلب واحد بس مستني، فبنقبل الرد
                // (Ack/Nak) حتى لو الرقم مختلف. قبل كده كان بيترمي → PAP: ERR_TIMEOUT رغم إن الميكروتيك قال Login ok
                if (received.id != currentID && received.code != PAP_CODE_AUTHENTICATE_ACK &&
                    received.code != PAP_CODE_AUTHENTICATE_NAK) continue

                when (received.code) {
                    PAP_CODE_AUTHENTICATE_ACK -> {
                        bridge.controlMailbox.send(
                            ControlMessage(Where.PAP, Result.PROCEEDED)
                        )
                    }

                    PAP_CODE_AUTHENTICATE_NAK -> {
                        val why = (received as? kittoku.osc.unit.ppp.auth.PAPAuthenticateAcknowledgement)
                            ?.message?.toString(Charsets.UTF_8)?.trim().orEmpty()
                        bridge.controlMailbox.send(
                            ControlMessage(Where.PAP, Result.ERR_AUTHENTICATION_FAILED, why.ifEmpty { null })
                        )
                    }
                }
            }
        }
    }

    private suspend fun sendPAPRequest(id: Byte) {
        PAPAuthenticateRequest().also {
            it.id = id
            // UTF-8 بدل US_ASCII: أي حرف مش إنجليزي في الباسورد كان بيتبعت «?» فالدخول يترفض
            it.idFiled = bridge.HOME_USERNAME.toByteArray(Charsets.UTF_8)
            it.passwordFiled = bridge.HOME_PASSWORD.toByteArray(Charsets.UTF_8)

            bridge.sslTerminal!!.send(it.toByteBuffer())
        }
    }

    internal fun cancel() {
        jobAuth?.cancel()
        mailbox.close()
    }
}
