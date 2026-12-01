import Foundation

// MARK: - E09 protocol constants
//
// Every value in this file comes from one of three sources, noted next to it where it matters:
//   * the protocol document of the research project (`REVERSE_ENGINEERING_EYEVUE_BLE_PROTOCOL.md`),
//   * the decompiled official Android app (`Command.java`, `SendCommandViaBle.java`),
//   * measurements on real glasses with the macOS research tool.
// Nothing here is guessed: a constant whose behaviour was never observed says so in its comment.

/// Namespace for the constants of the EYEVUE E09 Bluetooth Low Energy protocol.
public enum E09 {

    // MARK: GATT layout

    /// GATT identifiers, as strings so that this package does not depend on CoreBluetooth.
    /// The iOS app wraps them in `CBUUID`.
    public enum GATT {
        /// Vendor service that carries the whole protocol. **It is not advertised**: the glasses can only
        /// be recognised at scan time by their name and manufacturer data (see ``E09Advertisement``).
        public static let service = "0000AA12-0000-1000-8000-00805F9B34FB"
        /// Command channel, phone → glasses. Property `write` (with response).
        public static let commandWrite = "0000AA13-0000-1000-8000-00805F9B34FB"
        /// Command channel, glasses → phone. Property `notify`.
        public static let commandNotify = "0000AA14-0000-1000-8000-00805F9B34FB"
        /// File channel, glasses → phone. Property `notify`. Carries BLE photo previews.
        public static let fileNotify = "0000AA15-0000-1000-8000-00805F9B34FB"
        /// Standard Battery Service and its Battery Level characteristic (read + notify).
        public static let batteryService = "180F"
        public static let batteryLevel = "2A19"
        /// A second vendor service seen on the unit (`AE01` write-without-response, `AE02` notify).
        /// Its purpose has not been investigated; the app never uses it.
        public static let auxiliaryService = "AE00"
    }

    // MARK: Command identifiers

    /// Command identifiers (the byte after the length field of a command frame).
    ///
    /// The same identifier is used in both directions when the glasses answer a request, and for the
    /// spontaneous notifications the glasses push on their own (battery, volume, action sync, ...).
    public enum Command {
        /// `GET_BATTERY`. Request parameter `0x00`. Answer payload: see ``BatteryStatus``.
        public static let getBattery: UInt8 = 0x17
        /// `TAKE_PHOTO`. Parameter ``Param/takePhotoThumbnail`` stores a photo, ``Param/takePhotoHighQuality``
        /// returns a BLE preview and stores nothing (both verified on hardware). The ack payload is always `0x01`.
        public static let takePhoto: UInt8 = 0x22
        /// Spontaneous push when a recording is stopped by a button press (seen only as the thumbnail push).
        public static let recordVideoEvent: UInt8 = 0x23
        public static let stopRecordEvent: UInt8 = 0x24
        /// `APP_RECEIVE_WIFI_INFO`: the glasses announce their access-point SSID (zero-padded ASCII).
        public static let receiveWifiInfo: UInt8 = 0x25
        /// `RECORD_AUDIO` event pushed when the button starts an audio recording.
        public static let recordAudioEvent: UInt8 = 0x34
        /// `OPEN_WIFI`. Parameter ``Param/wifiAccessPoint`` starts the glasses' access point.
        public static let openWifi: UInt8 = 0x39
        /// `APP_PULL_THUMBNAIL_COUNT` request (parameter `0x00`); the answer is ``receiveThumbnailCount``.
        public static let pullThumbnailCount: UInt8 = 0x40
        /// Number of stored items. Also **pushed** by the glasses each time a photo/video/audio file is saved.
        public static let receiveThumbnailCount: UInt8 = 0x42
        /// `FILE_DOWNLOAD_FINISH`: end of a Wi-Fi import session. Parameters
        /// (``Param/downloadFinish``, ``Param/downloadNotClear``) leave the media untouched; the other value
        /// of the second parameter **deletes media on the glasses** and must never be sent by this app.
        public static let fileDownloadFinish: UInt8 = 0x44
        /// `APP_RECEIVE_VOICE_DATA`: one Opus packet of the microphone stream.
        public static let receiveVoiceData: UInt8 = 0x46
        /// `ACTION_SYNC`: nine or ten flags describing what the user just did on the glasses.
        public static let actionSync: UInt8 = 0x45
        /// Device status request (`0x48`, parameter `0x00`); also makes the glasses re-send gesture settings.
        public static let getDeviceStatus: UInt8 = 0x48
        /// Spontaneous battery push. **Encoded differently from the answer to ``getBattery``**.
        public static let batteryPush: UInt8 = 0x53
        /// `APP_GET_DEVICE_INFO`: firmware versions.
        public static let getDeviceInfo: UInt8 = 0x55
        /// `TIME`: clock synchronisation, see ``E09Clock``. The official app sends it on every connection.
        public static let time: UInt8 = 0x59
        /// `CUSTOMER_PID_VID`: project and customer codes.
        public static let customerPidVid: UInt8 = 0x64
        /// `DEVICE_CONNECT_A2DP` (104 in `Command.java`, parameter 0): asks the glasses to bring up the
        /// classic-Bluetooth audio link. What it does when the phone is not already paired is **not verified**.
        public static let connectA2dp: UInt8 = 0x68
        /// Spontaneous volume push (follows a volume swipe).
        public static let soundVolumePush: UInt8 = 0x69
        /// `APP_START_VOICE_RECOGNITION` / `APP_STOP_VOICE_RECOGNITION`: start/stop the microphone stream.
        public static let startVoiceRecognition: UInt8 = 0x57
        public static let stopVoiceRecognition: UInt8 = 0x56
        /// `GET_SUPPORT_FUNCTION`: capability bit mask.
        public static let getSupportFunction: UInt8 = 0x95

        // File-transfer frames on the AA15 characteristic use their own identifiers. They collide numerically
        // with the wake-word markers of the command channel (`0x97`/`0x99`), which is why frames must be
        // dispatched by *characteristic first*.
        public static let photoStart: UInt8 = 0x97
        public static let photoTransfer: UInt8 = 0x98
        public static let photoEnd: UInt8 = 0x99
    }

    // MARK: Parameters

    /// Parameter values (the payload byte(s) of a request).
    public enum Param {
        /// `TAKE_PHOTO` style that **stores** a photo like the physical button (`TAKE_PHOTO_THUMBNAIL` in the app).
        public static let takePhotoThumbnail: UInt8 = 0x30
        /// `TAKE_PHOTO` style that returns a 320×180 preview over BLE and stores nothing
        /// (`TAKE_PHOTO_HIGH_QUALITY` in the app, used by its AI photo recognition).
        public static let takePhotoHighQuality: UInt8 = 0x31
        /// `OPEN_WIFI` parameter selecting access-point mode.
        public static let wifiAccessPoint: UInt8 = 0x30
        /// Parameters of ``Command/fileDownloadFinish``: "finished" and "do NOT clear".
        public static let downloadFinish: UInt8 = 0x30
        public static let downloadNotClear: UInt8 = 0x01
        /// Generic "no argument" parameter used by most queries.
        public static let none: UInt8 = 0x00
    }

    // MARK: Framing

    /// Frame start markers.
    public enum Framing {
        /// Phone → glasses command frames start with `AB 55`.
        public static let phoneToGlasses: [UInt8] = [0xAB, 0x55]
        /// Glasses → phone command frames start with `AC 55`.
        public static let glassesToPhone: [UInt8] = [0xAC, 0x55]
        /// File-channel frames (photo transfer) start with `52 58` and end with a two-byte footer.
        public static let file: [UInt8] = [0x52, 0x58]
    }

    // MARK: Network

    /// Wi-Fi access-point facts (documented in the protocol document; the address and password are fixed
    /// and identical on every unit — see the project's security notes).
    public enum Wifi {
        public static let baseURL = "http://192.168.169.1/"
        public static let password = "12345678"
        public static let fileListPath = "app/getfilelist"
    }
}
