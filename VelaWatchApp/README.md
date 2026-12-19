# VelaWatchApp (Xiaomi Mi Band 10 — HyperOS / Vela)

Đây là **watchapp nhận dữ liệu (Cách B)** viết theo chuẩn **Xiaomi Vela QuickApp (`.ux` / JS)** khớp 100% với định dạng gói nhị phân `BandNavigationPacket` của app iOS `MiBand10Nav`.

## Cấu trúc
- `src/manifest.json`: Cấu hình thiết bị `watch`, `designWidth: 212` (đúng tỉ lệ màn hình dọc Mi Band 10).
- `src/app.ux`: Vòng đời ứng dụng.
- `src/common/packet_decoder.js`: Bộ ghép chunk (`[chunkIndex, totalChunks, payload...]`), kiểm tra magic `0x4D 0x42`, version `0x01`, CRC-16/CCITT và giải mã UTF-8.
- `src/pages/index/index.ux`: Giao diện trên vòng tay (đồng hồ trên cùng, mũi tên + mét + tên đường, rung nhẹ khi đổi hướng rẽ, hiển thị mini-map JPEG từ `internal://cache/minimap.jpg`).

---

## Tại sao bấm BLE thật không quét được Mi Band 10? (Và cách khắc phục)

1. **Nguyên nhân chính — Mi Band 10 đang ghép nối với Mi Fitness:**
   - Khi Mi Band 10 đã kết nối sẵn với ứng dụng **Mi Fitness** trên iPhone, vòng tay sẽ **ngừng phát sóng quảng bá BLE (advertising)**. Vì vậy hàm quét thông thường (`scanForPeripherals`) sẽ **không nhìn thấy nó**.
   - **Đã khắc phục trong bản cập nhật mới:** `RealMiBandTransport` giờ tự động gọi thêm `retrieveConnectedPeripherals(withServices:)` để lấy trực tiếp các thiết bị **đang kết nối sẵn với iOS** (kèm nhãn `"Đã kết nối với iOS (Mi Fitness)"`).
2. **Nguyên nhân phụ — Mi Band 10 ẩn tên hoặc dùng tên rút gọn:**
   - Bật tùy chọn mới **"Hiện tất cả thiết bị BLE (kể cả ẩn tên)"** trong tab **Cài đặt** khi đang ở chế độ `RealMiBandTransport`, sau đó bấm lại **Quét thiết bị**.
3. **Kiểm tra quyền Bluetooth trên iPhone:**
   - Vào **Cài đặt iOS → Quyền riêng tư & Bảo mật → Bluetooth** → đảm bảo công tắc của **Mi Band 10 Nav** đang **BẬT**.
   - Xem dòng log đầu tiên ở mục **Nhật ký gói tin** cuối tab **Cài đặt**:
     - Nếu thấy `CoreBluetooth đã sẵn sàng (PoweredOn)` → quyền Bluetooth OK.
     - Nếu thấy `Chưa cấp quyền Bluetooth` hoặc `Bluetooth đang tắt` → bật lại trong Cài đặt iOS rồi bấm **Quét thiết bị**.
4. **Thứ tự thao tác chuẩn để kiểm tra BLE thật:**
   1. Mở tab **Cài đặt** → chọn **`RealMiBandTransport (BLE thật)`**.
   2. Bật **"Hiện tất cả thiết bị BLE (kể cả ẩn tên)"** nếu chưa thấy Band 10.
   3. Nhấn **Quét thiết bị** → chờ 2–3 giây → chạm vào dòng **Xiaomi Smart Band 10 / Mi Band 10**.
   4. Mở mục **Vela Relay & GATT Explorer** ngay bên dưới để xem tất cả các **Service / Characteristic** mà iOS đọc được từ Band 10 (ký hiệu `W` = Write, `W-NR` = Write Without Response, `N` = Notify).
   5. Chạm **"Dùng"** ở characteristic ghi muốn thử rồi nhấn **"Gửi gói kiểm thử ngay"**.

---

## Cách đóng gói `.rpk` và cài lên Mi Band 10 (Chi tiết từng bước)

### Bước 1: Chuẩn bị công cụ trên máy tính
1. Tải và cài **AIoT IDE (Xiaomi Vela QuickApp IDE)** từ trang phát triển Xiaomi Vela (hoặc Node.js + `vela-cli` nếu build dòng lệnh).
2. Đăng ký tài khoản phát triển Xiaomi để tạo **chứng chỉ ký `.rpk`** (`private.pem` & `certificate.pem`). *(Chứng chỉ debug cũng dùng được cho máy thử nghiệm.)*

### Bước 2: Mở & kiểm tra dự án `VelaWatchApp`
1. Mở thư mục `VelaWatchApp/` trong **AIoT IDE**.
2. Kiểm tra file `src/manifest.json`:
   - `package`: `"com.miband10nav.watch"`
   - `deviceTypeList`: `["watch"]`
   - `config.designWidth`: `212`
3. Thêm một ảnh icon vuông nhỏ tên `logo.png` (ví dụ `192×192` px) vào `VelaWatchApp/src/common/logo.png` trước khi build bản phát hành.

### Bước 3: Build ra file `.rpk`
- Trong **AIoT IDE**: chọn **Build → Release / Debug Package** → lấy file `.rpk` xuất ra trong thư mục `dist/`.
- *(Nếu dùng dòng lệnh với `aiot-toolkit` / `vela-cli`, chạy `npm run build` hoặc `npm run release` trong thư mục dự án).*

### Bước 4: Cài `.rpk` lên Mi Band 10
- Cài file `.rpk` vừa build lên vòng tay bằng công cụ tương thích Xiaomi Vela / HyperOS (ví dụ **AstroBox** hoặc công cụ debug của AIoT IDE / Notify for Xiaomi tùy firmware).
- Mở app **MiBand10Nav** trên màn hình Mi Band 10 — bạn sẽ thấy đồng hồ, khung xanh `"Chờ kết nối..."` và ô mini-map bên dưới.

### Bước 5: Lưu ý quan trọng về kết nối iOS ↔ Mi Band 10
- Trên **Android**, app companion có thể dùng SDK Interconnect của Xiaomi để nói chuyện trực tiếp với `@system.interconnect` trong watchapp.
- Trên **iOS**, Xiaomi **Mi Fitness** giữ khóa phiên mã hóa riêng nên app iOS bên thứ ba **không thể gọi thẳng Interconnect của Mi Fitness**. Để dữ liệu từ app iOS này chảy vào watchapp trên Band 10, bạn cần **một trong hai cầu nối**:
  1. **BLE Relay / GATT tùy chỉnh** (điền UUID trong mục **Vela Relay & GATT Explorer** của app iOS), hoặc
  2. **Trung gian (bridge)** nhận gói `BandNavigationPacket` qua BLE từ iPhone rồi chuyển tiếp vào Mi Band 10.
