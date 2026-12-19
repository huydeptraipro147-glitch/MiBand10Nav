# MiBand10Nav — iOS SwiftUI + Xiaomi Mi Band 10 (Vela `.rpk`) Navigation Companion

Dự án mã nguồn mở đồng hành dẫn đường thời gian thực từ **iPhone (Swift 5.9 / SwiftUI / MapKit / CoreLocation / CoreBluetooth)** sang **Xiaomi Smart Band 10 (Vela OS / HyperOS, màn hình con nhộng 212×520 px)** thông qua giao thức Xiaomi BLE V2 & AppLink (`@system.interconnect`).

![System Architecture & BLE V2 AppLink Pipeline](docs/images/01_architecture_ble_v2_applink.png)

---

## 1. Cấu trúc mã nguồn chính

| Thành phần | Đường dẫn | Vai trò |
|---|---|---|
| **iOS App Entry** | `MiBand10Nav/App/MiBand10NavApp.swift` | Khởi tạo `NavigationManager` + `BandBridgeManager`, nối luồng vị trí/tuyến đường. |
| **Models & Framing** | `MiBand10Nav/Models/` (`NavModels.swift`, `BandPacket.swift`, `PureSQLiteWALAndBPList.swift`, `MiFitnessProfileImporter.swift`) | Định nghĩa packet nhị phân (`0x4D 0x42`, CRC-16/CCITT), đọc hồ sơ Mi Fitness (`MHWCahe` / `manifest.sqlite-wal`), cấu hình giao diện Band. |
| **BLE V2 & Transport** | `MiBand10Nav/Transport/` (`BandTransport.swift`, `MockBandTransport.swift`, `RealMiBandTransport.swift`, `MiWearBLEV2Session.swift`, `XiaomiCloudAuthService.swift`) | Kiến trúc Mock-First + giao thức Xiaomi BLE V2 (`0xA5 0xA5`, AES-128-CTR/CCM, HKDF, `CH_PB`, `CH_MASS`, AppLink `20/0..20/9`). |
| **Route Renderer & Bridge** | `MiBand10Nav/Managers/` (`NavigationManager.swift`, `MiniMapRenderer.swift`, `BandBridgeManager.swift`, `LocalNotificationRelay.swift`, `RemoteDebugLogger.swift`) | Tính tuyến `MKDirections`, vẽ PNG tuyến đường thuần OLED `#000000` (có tách đoạn đã đi/chưa đi + mốc `35 m`), nén 8-bit Indexed PNG (~1.5–3 KB) và đẩy live mỗi `1.0s`. |
| **SwiftUI Views** | `MiBand10Nav/Views/` (`ContentView.swift`, `NavigationTabView.swift`, `BandPreviewTabView.swift`, `SettingsTabView.swift`, ...) | 3 tab: **Giao diện** (mô phỏng con nhộng 212×520), **Dẫn đường** (MapKit 2D/3D, `MKLocalSearch`), **Cài đặt** (kết nối BLE, cài `.rpk` 1 chạm). |
| **WatchApp `.rpk` nhúng sẵn** | `MiBand10Nav/MiBand10NavWatch.rpk` | Bản `.rpk` biên dịch sẵn nhúng trực tiếp vào `.ipa` để cài sang Mi Band 10 chỉ với 1 chạm. |
| **Vela WatchApp Source** | `VelaWatchApp/src/` (`manifest.json`, `app.ux`, `pages/index/index.ux`, `common/packet_decoder.js`) | Mã nguồn QuickApp Vela chạy trên Xiaomi Smart Band 10. |
| **CI/CD Xcode Build** | `.github/workflows/build.yml`, `project.yml`, `MiBand10Nav.xcodeproj/` | Workflow GitHub Actions (`macos-latest`) build `.ipa` không ký dùng cho Sideloadly / AltStore / TrollStore. |
| **PC Debug Monitor** | `tools/pc_debug_receiver.ps1` | Server HTTP nhẹ trên Windows nhận log trực tiếp qua Wi-Fi từ iPhone khi gỡ lỗi BLE. |

---

## 2. Giao thức BLE V2, Nạp `.rpk` & Live AppLink

![BLE V2 Handshake, .rpk Install & Live AppLink](docs/images/02_ble_v2_auth_and_rpk_flow.png)

Tài liệu chi tiết từng byte khung gói, Protobuf field ID và lưu ý chống tràn RAM LVGL trên Mi Band 10 xem tại:
- [MIBAND10_RPK_PROTOCOL_GUIDE.md](docs/MIBAND10_RPK_PROTOCOL_GUIDE.md)

---

## 3. Giao diện Mi Band 10 (`212 × 520 px` Capsule OLED)

![Mi Band 10 True Capsule Display Layouts](docs/images/03_miband10_ui_layouts.png)

- **Fullscreen Route-Only OLED (mặc định):** Nền đen `#000000` tuyệt đối, tuyến đường cyan `#38bdf8` (viền `#1e40af`), đoạn đã đi tối màu `#163055`, hàng mũi tên mốc mỗi `35 m` gắn cố định theo mặt đường để thấy tiến trình rõ rệt cả trên đường thẳng, cùng thẻ chỉ dẫn đáy bo cong `88 px` ôm sát viền dưới đồng hồ.
- **Split Mode:** Chia thẻ xanh trên + khung bản đồ dưới.
- **Standby Overview:** Khi ở chế độ chờ (`isNavigating = false`), iPhone tự động thu toàn bộ tuyến đường vào khung hình an toàn để xem trước trên Band.

---

## 4. Hướng dẫn Build & Phát triển tiếp

### A. Build WatchApp `.rpk` (Windows / macOS / Linux)
Yêu cầu **Node.js 18+** (hoặc 20/24):
```bash
cd VelaWatchApp
npm install
npx aiot-toolkit build
```
File `.rpk` sinh ra nằm tại `VelaWatchApp/dist/com.miband10nav.watch.debug.<version>.rpk`.
Để cập nhật bản `.rpk` nhúng sẵn vào iPhone `.ipa`, copy đè file này thành `MiBand10Nav/MiBand10NavWatch.rpk`.

### B. Build iOS `.ipa`
1. **Trên macOS có Xcode 15+:** Mở `MiBand10Nav.xcodeproj` (hoặc chạy `xcodegen generate` từ `project.yml`) rồi build lên iPhone / tạo archive.
2. **Qua GitHub Actions (không cần máy Mac):** Đẩy code lên repo GitHub cá nhân của bạn — workflow `.github/workflows/build.yml` trên `macos-latest` sẽ tự động biên dịch và xuất artifact `MiBand10Nav-unsigned-ipa`.

### C. Gỡ lỗi không dây bằng PC Debug Receiver (tuỳ chọn)
Trên máy tính Windows cùng mạng Wi-Fi với iPhone:
```powershell
powershell -ExecutionPolicy Bypass -File .\tools\pc_debug_receiver.ps1
```
Nhập URL LAN hiện trên terminal (ví dụ `http://<LAN_IP>:8765/log`) vào mục **Công cụ nhà phát triển** trong tab **Cài đặt** trên iPhone.

---

## 5. Lưu ý quyền riêng tư khi sử dụng thiết bị thật
- Gói mã nguồn này **không chứa** `AuthKey`, địa chỉ `MAC`, `Peripheral UUID`, hay lịch sử kết nối cá nhân nào.
- Người phát triển tự trích xuất `AuthKey` (16 byte / 32 hex) + `MAC` + `Peripheral UUID` từ thư mục Mi Fitness trên máy của mình (tab **Cài đặt -> Nhập Auth Key từ Mi Fitness / Thủ công**) hoặc đăng nhập Xiaomi để đồng bộ thiết bị riêng.
[Uploading README.md…]()
