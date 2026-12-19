# Hướng dẫn Kết nối BLE V2, Cấu trúc & Cách Tạo File `.rpk` Chuẩn cho Xiaomi Mi Band 10 (iOS)

Tài liệu này mô tả đầy đủ giao thức kết nối BLE V2 trực tiếp từ iPhone tới **Xiaomi Smart Band 10 (`miwear.watch.o66gl`, Vela OS / HyperOS)**, quy trình nạp file `.rpk`, giao thức **AppLink (`@system.interconnect`)**, và cấu trúc chuẩn để tạo WatchApp `.rpk` tự mở và trao đổi dữ liệu/ảnh với app iOS.

![Architecture Overview](images/01_architecture_ble_v2_applink.png)

![BLE V2 Handshake and RPK Flow](images/02_ble_v2_auth_and_rpk_flow.png)

---

## 1. Thông tin phần cứng & Điều kiện kết nối trên iPhone

### 1.1. Lấy `MAC`, `AuthKey` (16 bytes) & `Peripheral UUID` từ Mi Fitness
Ứng dụng iOS đọc trực tiếp thư mục dữ liệu công khai của Mi Fitness (`MHWCahe/VirtualDevice_registerList/`):
- File SQLite WAL (`manifest.sqlite-wal`) lưu các bản ghi `Binary Property List` (`bplist00`) ghép nối `DeviceModel`, `MAC`, `AuthKey (32 ký tự hex = 16 byte)` và `peripheralID (UUID CoreBluetooth)`.
- Trên iOS, Mi Band 10 thường không quảng bá lại sau khi đã ghép đôi hệ thống với Mi Fitness — vì vậy phải kết nối trực tiếp bằng:
  ```swift
  centralManager.retrievePeripherals(withIdentifiers: [peripheralUUID])
  // dự phòng: centralManager.retrieveConnectedPeripherals(withServices: [CBUUID(string: "FEE0")])
  ```

### 1.2. GATT Services & Characteristics (Xiaomi BLE V2)
- **RX (Notify từ Band -> iPhone):** `0000005E-0000-1000-8000-00805F9B34FB` (`005E`)
- **TX (Write Without Response từ iPhone -> Band):** `0000005F-0000-1000-8000-00805F9B34FB` (`005F`)
- Cần bật `setNotifyValue(true, for: 005E)` trước khi bắt đầu handshake.

---

## 2. Giao thức Khung (Framing) & Xác thực BLE V2

### 2.1. Cấu trúc khung `0xA5 0xA5` (Vela v5)
Cả hai chiều đều dùng chung định dạng khung Little-Endian:
```text
[0..1]  Magic:     0xA5 0xA5
[2]     PktType:   0=NACK, 1=ACK, 2=SessionConfig, 3=Data
[3]     Seq:       Số thứ tự UInt8 (0..255 xoay vòng)
[4..5]  Length:    Độ dài body (UInt16 LE)
[6..7]  CRC16:     CRC-16/ARC (poly 0xA001, init 0x0000) tính trên `body`
[8..]   Body:
          - Với Data (type=3): [channel u8] [opcode u8] [payload...]
            • channel: 1 = Pb (Protobuf Command), 2 = Mass (Nạp file)
            • opcode:  1 = Plain (không mã hóa), 2 = Encrypted (AES-128-CTR)
```
> **Quy tắc bắt buộc:** Mỗi khi nhận khung `Data (type=3)` từ Band, iPhone **phải gửi ngay khung `ACK (type=1)`** có cùng `seq` và `body` rỗng. Ngoài ra cần keepalive đọc `DeviceInfo (type=2, subtype=2)` mỗi ~12 giây để tránh timeout.

### 2.2. Bắt tay xác thực 3 bước (Mutual Auth)
1. **SessionConfig (`pktType=2, seq=0`):** gửi payload cấu hình MTU/window (`a5a5 02 00 1600 ...`). Chờ Band trả `PKT_SESSION`.
2. **`AUTH_NONCE` (`Command type=1, subtype=26`, `ch=1, op=1`):**
   - Phone gửi `phoneNonce` (16 byte ngẫu nhiên).
   - Band trả về `watchNonce` (16 byte) + `watchHmac` (32 byte).
   - Sinh khóa phiên:
     ```text
     baseKey = HMAC-SHA256(key = phoneNonce || watchNonce, msg = authKey16)
     OKM     = HKDF-Expand(baseKey, info = "miwear-auth", len = 64)
     decKey  = OKM[0..<16],  encKey = OKM[16..<32]
     decNonce= OKM[32..<36], encNonce= OKM[36..<40]
     ```
   - Kiểm tra `watchHmac == HMAC-SHA256(key = decKey, msg = watchNonce || phoneNonce)`.
3. **`AUTH_CONFIRM` (`Command type=1, subtype=27`, `ch=1, op=1`):**
   - `encryptedNonces = HMAC-SHA256(key = encKey, msg = phoneNonce || watchNonce)`
   - `encryptedDeviceInfo = AES-128-CCM(key = encKey, nonce12 = encNonce + 8 byte 0, tag = 4 byte)` của `CompanionDevice`.
   - Khi Band xác nhận thành công, mọi lệnh Protobuf trên `channel = 1` từ đây dùng **`opcode = 2` (`AES-128-CTR`, IV = `encKey` để gửi / `decKey` để giải mã nhận)**.

---

## 3. Quy trình Nạp File `.rpk` Chuẩn Lên Mi Band 10 (BLE V2)

Tất cả lệnh điều khiển đi qua `Command` (`channel=1, opcode=2`):
- `Command.type = 20` (`ThirdPartyRpk`, payload ở `field 22`)
- `Command.type = 22` (`DataUpload`, payload ở `field 24`)

### Bước 1: Đọc danh sách app & lấy `fingerprint` (`20/0`)
- Phone gửi `Command{ type: 20, subtype: 0 }` (body rỗng).
- Band trả `Rpk.rpkList (field 1)` gồm danh sách `RpkInfoList`:
  - `field 1 (string)`: `package_name` (VD: `"com.miband10nav.watch"`)
  - `field 2 (bytes)`: **`fingerprint` (20 byte SHA — bắt buộc lưu lại để mở app và nhắn tin)**
  - `field 3 (uint32)`: `version_code`
  - `field 5 (string)`: `app_name`

### Bước 2: Xin phép cài `.rpk` (`20/1`)
- Phone gửi `Command{ type: 20, subtype: 1 }` với `Rpk.rpkInfo (field 2)`:
  - `field 1`: `id` = tên package trong `manifest.json` (VD: `"com.miband10nav.watch"`, **đã cắt bỏ `.debug.1.0.x`**)
  - **`field 2`: `unknown2 = 3`** *(bắt buộc bằng `3`, nếu đặt `1` Band sẽ từ chối!)*
  - `field 3`: `size` = kích thước file `.rpk` (bytes)
- Band tự trả về `Rpk.rpkInstallStart (field 3)` với `cmd`: **`cmd == 0` là duyệt cài đặt**. *(iPhone không tự gửi `subtype=2`).*

### Bước 3: Xin cấp phát truyền file (`22/0`)
Ngay khi nhận `cmd == 0`, gửi `Command{ type: 22, subtype: 0 }` (`DataUpload.dataUploadRequest`, `field 1`):
- `field 1`: `uploadType = 64` (`0x40`, dự phòng `8` nếu Band báo `errno != 0`)
- `field 2`: `md5` (16 bytes của file `.rpk`)
- `field 3`: `size` (`UInt32`)
- Band trả về `dataUploadAck (field 2)`: kiểm tra `errno == 0` và đọc `chunkSize`.

### Bước 4: Đẩy khối file qua kênh `CH_MASS` (`channel = 2`, **`opcode = 1` PLAIN!**)
> **Cực kỳ quan trọng:** Dù phiên đang mã hóa, dữ liệu khối trên `channel = 2` (`CH_MASS`) **PHẢI dùng `opcode = 1` (Plain)**, nếu mã hóa Band sẽ âm thầm bỏ qua!
1. Tạo `inner`:
   ```text
   [0x00] [uploadType u8] [md5 16B] [rpkLength u32 LE] [rpkData ...]
   ```
2. Nối `CRC-32 IEEE (u32 LE)` của toàn bộ `inner` -> thành `blob`.
3. Chia `blob` thành các mảnh `fragSize <= 880` bytes (tổng số mảnh `total`, thứ tự `index` từ `1..total`).
4. Gửi từng mảnh cách nhau `~65 ms`:
   ```text
   Payload = [channel=2] [opcode=1] [total u16 LE] [index u16 LE] [slice]
   ```
5. Chờ ~3 giây để Band ghi flash, rồi gọi lại `20/0` để xác nhận app đã xuất hiện và lấy `fingerprint` mới.

---

## 4. Giao thức Tự Mở App & Giao tiếp `@system.interconnect` (`20/4`, `20/6`, `20/7`, `20/8`, `20/9`)

| Subtype | Hướng | Field trong `Rpk (22)` | Chức năng |
|---|---|---|---|
| `20/4` | Phone -> Band | `field 6` (`LaunchInfo`) | **Tự mở app** (`{ field 1: BasicInfo(pkg, fp), field 2: uri("") }`) |
| `20/6` | Band -> Phone | `field 5` (`BasicInfo`) | Band báo app vừa mở `@system.interconnect` |
| `20/7` | Phone -> Band | `field 8` (`PhoneAppStatus`) | **Báo Online** (`{ field 1: BasicInfo(pkg, fp), field 2: 1 }` — **bắt buộc**, thiếu sẽ lỗi `1006`) |
| `20/8` | Phone -> Band | `field 9` (`MessageContent`) | Gửi dữ liệu UTF-8 JSON vào `conn.onmessage` (`{ field 1: BasicInfo, field 2: data }`) |
| `20/9` | Band -> Phone | `field 9` (`MessageContent`) | Nhận JSON từ `conn.send({ data: ... })` của app trên vòng |

---

## 5. Cách Tạo Một File `.rpk` Chuẩn Tương Thích & Ổn Định Cho Mi Band 10

### 5.1. Yêu cầu công cụ build
- Node.js + `@aiot-toolkit/cli` (`aiot-toolkit build`)
- Thư mục chuẩn `VelaWatchApp/`:
  - `src/manifest.json`
  - `src/common/logo.png` (icon PNG vuông ~112x112)
  - `src/pages/index/index.ux`

### 5.2. `manifest.json` chuẩn cho Mi Band 10 (212 × 520 px)
```json
{
  "package": "com.miband10nav.watch",
  "name": "MiBand10Nav",
  "versionName": "1.0.6",
  "versionCode": 7,
  "minPlatformVersion": 1000,
  "deviceTypeList": ["watch"],
  "icon": "/common/logo.png",
  "features": [
    { "name": "system.prompt" },
    { "name": "system.device" },
    { "name": "system.interconnect" },
    { "name": "system.file" },
    { "name": "system.vibrator" }
  ],
  "config": {
    "logLevel": "info",
    "designWidth": 212
  },
  "router": {
    "entry": "pages/index",
    "pages": {
      "pages/index": { "component": "index" }
    }
  }
}
```

### 5.3. Chuẩn giao tiếp JSON trong `index.ux`
1. **Khi app khởi động / hiện lại (`onInit` / `onShow`):**
   - Gọi `this.conn = interconnect.instance()` và gửi `{ data: { t: 'hello', v: 6 } }` (delay ~150 ms) để iPhone trả về `20/7 CONNECTED`.
   - Lưu ý: Trên Band 10, `conn.send({ data: ... })` bắt buộc truyền **Object**, không truyền raw string.
2. **Đọc cấu hình giao diện (`t: "cfg"` hoặc nhúng kèm trong `t: "nav"`):**
   - `lay`: `"full"` (tràn màn hình Gnavi) hoặc `"split"` (thẻ xanh trên + bản đồ dưới)
   - `sc`: `1|0` (hiện đồng hồ), `ss`: `1|0` (hiện tốc độ), `big`: `1|0` (chữ lớn), `op`: `55..95` (độ đậm nền thẻ %)
3. **Đọc chỉ dẫn tức thì (`t: "nav"`):**
   - `{ "t": "nav", "seq": 12, "dir": 7, "dist": 150, "st": "Đường Nguyễn Huệ", "spd": 34, "hdg": 24, "clk": "22:10", "nav": 1, ... }`
   - Luôn tách riêng gói `nav` (~150 B) khỏi gói ảnh để con số mét, hướng rẽ và tốc độ nhảy tức thì.
![Mi Band 10 UI Layouts](images/03_miband10_ui_layouts.png)

4. **Truyền & hiển thị ảnh tuyến đường (`t: "map"` -> `.png`):**
   - **Bắt buộc dùng định dạng `.png` (`Indexed PNG 8-bit`, bảng 16 màu phẳng, độ phân giải chuẩn tỷ lệ con nhộng `144×354` / `176×432` / `212×520`, dung lượng chỉ `~1.5–3 KB` khi ở chế độ Tuyến đường thuần OLED `#000000`)** — thành phần `<image>` trên Mi Band 10 (Vela/LVGL) không giải mã JPEG từ `internal://files/`.
   - Chia Base64 thành các mảnh `<= 780` ký tự gửi cách nhau `~65 ms`:
     `{ "t": "map", "seq": 12, "i": 0, "n": 3, "d": "<base64_slice>" }`
   - Sau `550 ms` nếu thiếu mảnh nào, WatchApp tự gửi `{ "t": "map_miss", "seq": 12, "miss": [idx...] }` để iPhone gửi bù đúng mảnh rơi.
   - Ghi bằng `file.writeArrayBuffer({ uri: 'internal://files/map_0.png', buffer: uint8Array })` (luân phiên `map_0.png` / `map_1.png`, **tuyệt đối không nối `?t=` vào URI nội bộ**).
5. **Quy tắc chống tràn RAM / giật khung hình trên Mi Band 10:**
   - Phải đặt khóa `isWritingMap` (nếu đang ghi file mà có ảnh mới thì chỉ giữ lại 1 bản mới nhất trong `pendingWrite`) và kiểm tra `isStaleSequence(seq)` để ảnh đến muộn không ghi đè ảnh mới hơn.
   - Xóa `map_0.png` / `map_1.png` cũ trong `onInit()` khi khởi động app để tránh hiển thị cache phiên trước, và gọi `file.delete` xóa slot cũ ~100 ms sau khi chuyển URI.
   - Giới hạn tần suất đẩy ảnh PNG từ iPhone ổn định ở **`~0.85–1.0 giây/ảnh`** (trong khi gói chữ/số `nav` vẫn chạy tức thì).
   - Căn đồng hồ ở chính giữa đỉnh (`top: 8px; left: 56px; width: 100px`) và bo cong đáy thẻ chỉ dẫn (`border-bottom-left-radius: 88px; border-bottom-right-radius: 88px`) để khớp chuẩn bán nguyệt `212 × 520 px` của Mi Band 10.
