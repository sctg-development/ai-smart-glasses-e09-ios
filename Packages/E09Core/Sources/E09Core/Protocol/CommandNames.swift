import Foundation

// MARK: - Human-readable command names

/// Names for the command identifiers the glasses send, for logs and the live event screen.
public enum CommandNames {

    /// - Parameter command: a command identifier from the command channel.
    /// - Returns: its symbolic name (`BATTERY_PUSH`, `ACTION_SYNC`, ...), or `CMD_0xNN` for an unknown one.
    public static func name(_ command: UInt8) -> String {
        switch command {
        case E09.Command.getBattery: return "BATTERY_ANSWER"
        case E09.Command.takePhoto: return "TAKE_PHOTO_ACK"
        case E09.Command.recordVideoEvent: return "RECORD_VIDEO_EVENT"
        case E09.Command.stopRecordEvent: return "STOP_RECORD_EVENT"
        case E09.Command.receiveWifiInfo: return "WIFI_INFO"
        case E09.Command.recordAudioEvent: return "RECORD_AUDIO_EVENT"
        case E09.Command.openWifi: return "OPEN_WIFI_ACK"
        case E09.Command.receiveThumbnailCount: return "THUMBNAIL_COUNT_PUSH"
        case E09.Command.fileDownloadFinish: return "FILE_DOWNLOAD_FINISH_ACK"
        case E09.Command.receiveVoiceData: return "VOICE_DATA"
        case E09.Command.actionSync: return "ACTION_SYNC"
        case E09.Command.batteryPush: return "BATTERY_PUSH"
        case E09.Command.getDeviceInfo: return "DEVICE_INFO"
        case E09.Command.time: return "TIME_ACK"
        case E09.Command.customerPidVid: return "PID_VID"
        case E09.Command.connectA2dp: return "CONNECT_A2DP_ACK"
        case E09.Command.soundVolumePush: return "SOUND_VOLUME_PUSH"
        case E09.Command.getSupportFunction: return "SUPPORT_FUNCTION"
        case E09.Command.startVoiceRecognition: return "START_VOICE_ACK"
        case E09.Command.stopVoiceRecognition: return "STOP_VOICE_ACK"
        default: return String(format: "CMD_0x%02X", command)
        }
    }

    /// One-line description of a frame: its name, plus the decoded flags for `ACTION_SYNC` and the raw payload
    /// hex for everything else except the microphone stream (50 per second, never worth printing).
    public static func describe(_ frame: CommandFrame) -> String {
        let name = name(frame.command)
        if frame.command == E09.Command.receiveVoiceData { return "\(name) (\(frame.payload.count) bytes)" }
        if frame.command == E09.Command.actionSync, let flags = ActionSyncFlags.decode(frame.payload) {
            return "\(name){\(flags.description)}"
        }
        return frame.payload.isEmpty ? name : "\(name) \(ThumbnailCount.hex(frame.payload))"
    }
}
