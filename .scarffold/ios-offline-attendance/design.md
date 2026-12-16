# App iOS điểm danh khuôn mặt có chế độ offline: thiết kế

Ngày: 2026-12-16. Trạng thái: chờ duyệt.

## 1. Mục đích

Mỗi người tự điểm danh bằng iPhone của mình. App native Swift gọi tới server hiện có (FastAPI, SCRFD, MiniFASNet, ArcFace R50). Khi không có mạng, app vẫn điểm danh được, giữ lượt chờ trên máy và gửi lên khi có mạng. Server kiểm tra lại mọi lượt offline trước khi tính.

Vì sao: người dùng điểm danh ở nơi sóng yếu hoặc mất mạng, và không thể bắt họ chờ. Điểm danh offline vẫn phải đáng tin tương đương online nên server giữ quyền quyết định cuối.

Đây là prototype. Chống gian lận mức tối thiểu, nhưng thiết kế không được chặn đường nâng cấp sau.

## 2. Mục tiêu, ngoài phạm vi, điều phải tránh

**Mục tiêu**
- App iOS (Swift, SwiftUI): đăng nhập, tự đăng ký khuôn mặt, điểm danh online và offline, xem lượt chờ gửi.
- Server: đăng nhập bằng token, mô hình nhận diện nhẹ cho vector thứ hai, tải mẫu của chính người dùng, nhận lượt offline hàng loạt, kiểm tra lại bằng R50 và liveness.
- Admin vẫn đăng ký người dùng từ web như hiện tại; hai cách đăng ký cùng dùng một luồng ở server.

**Ngoài phạm vi (bước này)**
- Android, SSO, geofence, push, liveness chủ động (chớp mắt, quay đầu), nhiều thiết bị cho một tài khoản, phát hành qua App Store, attestation (App Attest).
- Xác minh người tự đăng ký (prototype bỏ qua có chủ ý).

**Điều phải tránh (thất bại dù chạy được)**
- Điện thoại giữ mẫu khuôn mặt của người khác.
- Client tự quyết định điểm danh có hiệu lực mà server không kiểm tra lại.
- Mất hoặc lặng lẽ bỏ lượt điểm danh offline.

## 3. Ràng buộc

- Môi trường phát triển hiện tại là Linux: viết được Swift và server, nhưng build, chạy thử và kiểm tra trên iPhone thật cần Mac với Xcode.
- Server hiện không có xác thực, không có cột vector thứ hai, không có đồng bộ.
- Vector của R50 (server) và mô hình nhẹ (máy) không so sánh được với nhau, nên mỗi mô hình có bộ vector riêng.
- Ngưỡng hiện tại: match 0.40, liveness 0.50, chống trùng 300 giây, kích thước mặt tối thiểu 80 px (biến môi trường trong `server/app.py`).

## 4. Các hướng đã cân nhắc

**Cách chạy mô hình trên iPhone (đã chọn A)**
- **A. ONNX Runtime Mobile dùng cùng file ONNX với server** (chọn): ít lệch kết quả giữa hai phía, MiniFASNet chạy luôn, có thể bật CoreML bên trong. Đổi lại app nặng thêm.
- B. Chuyển Core ML và dùng Vision: nhẹ hơn nhưng phải chuyển đổi, kiểm tra độ khớp, và Vision không cho đúng 5 điểm mốc như SCRFD nên căn chỉnh mặt khác đi.
- C. Lai Vision và ONNX: phức tạp hơn, lợi ích chưa rõ ở prototype.

**Gallery trên máy (đã chọn 1:1):** chỉ tải mẫu của chính người đăng nhập (so 1:1). Không tải nhiều người, vì lộ dữ liệu người khác nếu mất máy và độ chính xác thấp hơn.

**Ai tính vector (đã chọn server):** app chỉ gửi ảnh khi đăng ký, server tính vector cho cả R50 và mô hình nhẹ. Không để máy tự tính vector đăng ký, vì server mất bản R50 cần để kiểm tra lại.

## 5. Thiết kế

### 5.1 Mô hình trên máy
- Phát hiện mặt và 5 điểm mốc: `det_500m` (SCRFD nhỏ). Nhận diện: `w600k_mbf` (MobileFaceNet, vector 512 chiều). Cả hai có trong bộ InsightFace buffalo_s/sc, dùng chung cách căn chỉnh 112×112 với R50. **Cần tải về kiểm tra tên file, cấu hình tiền xử lý và giấy phép trước khi dùng.**
- Liveness: dùng lại hai file `MiniFASNetV2.onnx` và `MiniFASNetV1SE.onnx` (cùng cách cắt và hệ số 2.7, 4.0 như `server/engine.py`).
- Chạy bằng ONNX Runtime Mobile; bật CoreML execution provider nếu có, quay về CPU nếu không.
- Hướng đầu (yaw, pitch) tính từ 5 điểm mốc theo đúng công thức của `/api/pose` để đăng ký có hướng dẫn trong app giống web.

### 5.2 Luồng người dùng
```
Đăng nhập (mã + mật khẩu) ─ hoặc ─ Tạo tài khoản
   │
   ├─ chưa có mẫu → Đăng ký khuôn mặt (chụp 6–8 ảnh theo hướng dẫn) → gửi server
   └─ đã có mẫu   → Điểm danh
Điểm danh:  camera → kiểm tra (mặt, kích thước, mờ) → liveness → so mẫu → kết quả
Thanh trạng thái:  Online  |  Offline · n lượt chờ gửi
```

### 5.3 Online
App gửi khung hình lên `/api/me/attendance`; server so 1:1 với mẫu R50 của người đăng nhập và quyết định.

### 5.4 Offline
1. Khi có mạng và đã đăng nhập, app tải mẫu mô hình nhẹ của chính mình (`GET /api/me/template`) cùng ngưỡng và thời gian chống trùng, rồi lưu trong Keychain. Tải lại khi server báo phiên bản mới.
2. Mất mạng: app chạy phát hiện → liveness → vector → cosine với mẫu đã lưu. Đạt cả hai ngưỡng thì ghi một lượt vào hàng đợi.
3. Mỗi lượt gồm: `client_id` (UUID), `captured_at` (giờ đồng hồ máy), giá trị đồng hồ đơn điệu lúc chụp và lúc khởi động, `similarity`, `liveness`, phiên bản mô hình, và khung hình đã mã hoá (AES-GCM, khoá trong Keychain).
4. Chống trùng trên máy theo `COOLDOWN_SEC` nhận từ server.
5. Có mạng lại (và khi mở app), app gửi hàng loạt lượt chờ (`POST /api/me/attendance/batch`), giải mã khung hình để gửi qua HTTPS. Mỗi lượt nhận lại một trạng thái và được xoá khỏi hàng đợi khi server đã trả lời.

### 5.5 Server kiểm tra lại
Với mỗi lượt: giải mã ảnh, chạy phát hiện, liveness, R50, so với các vector R50 của người dùng. Đạt ngưỡng server thì ghi `accepted`. Không đạt thì ghi `rejected` kèm lý do (`no_face`, `spoof`, `mismatch`, `too_small`). Trùng `client_id` thì trả `duplicate` mà không ghi lại. Chống trùng 300 giây tính theo `captured_at`. Lượt có `captured_at` ở tương lai hoặc lệch đồng hồ đơn điệu bất thường bị đánh dấu `suspicious_time` nhưng vẫn lưu để quản trị viên xem.

### 5.6 API mới
| Method | Path | Ghi chú |
|---|---|---|
| POST | `/api/auth/signup` | `code`, `name`, `password`; tạo người dùng (không xác minh ở prototype) |
| POST | `/api/auth/login` | `code`, `password` → token, thông tin người dùng |
| POST | `/api/me/enroll` | cần token; nhiều ảnh; dùng lại logic của `/api/enroll`, tính cả hai loại vector |
| GET | `/api/me/template` | cần token; `version`, `model`, `dim`, các vector (float32 base64), ngưỡng, cooldown |
| POST | `/api/me/attendance` | cần token; một khung hình, so 1:1 bằng R50 |
| POST | `/api/me/attendance/batch` | cần token; nhiều lượt offline (multipart: JSON + ảnh); trả trạng thái từng `client_id` |

Giữ nguyên `/api/enroll`, `/api/attendance`, `/api/pose` cho web và trạm dùng chung.

### 5.7 Dữ liệu (server)
- `users`: thêm `password_hash` (bcrypt hoặc argon2). Người do admin đăng ký từ web có mật khẩu ban đầu bằng mã của họ (**lựa chọn của tôi**, ghi chú phải đổi trước khi dùng thật).
- `embeddings`: thêm cột `model` (`arcface_r50` hoặc `mbf`).
- `logs`: thêm `source` (`online`/`offline`), `client_id` (duy nhất), `captured_at`, `status`, `reason`, `recheck_similarity`, `recheck_liveness`, `suspicious_time`.
- Token: ký bằng khoá bí mật trong biến môi trường, hạn dài (30 ngày) để không bị hết hạn khi đang offline.

### 5.8 Bảo mật (mức prototype)
- Mẫu và khoá mã hoá lưu trong Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
- Hàng đợi lượt chờ lưu bằng SQLite hoặc SwiftData, khung hình mã hoá AES-GCM.
- Giao tiếp qua HTTPS.
- Đăng xuất khi còn lượt chờ: cảnh báo, và chỉ xoá mẫu cùng hàng đợi nếu người dùng xác nhận.
- Chưa có: App Attest, phát hiện jailbreak, certificate pinning, xác minh khi tự đăng ký. Đây là việc phải làm trước khi dùng thật.

### 5.9 Cấu trúc app
SwiftUI; AVFoundation cho camera; ONNX Runtime Mobile (Swift Package hoặc CocoaPods, builder chọn); URLSession; Keychain; SQLite hoặc SwiftData; BackgroundTasks để gửi lượt chờ khi có mạng. Mô-đun gợi ý: `Auth`, `Camera`, `Vision` (detector, aligner, embedder, liveness), `Enrollment`, `Attendance`, `OfflineQueue`, `Sync`, `API`.

### 5.10 Kiểm thử
- **Server:** kiểm thử các endpoint mới (đăng nhập, tải mẫu, gửi lô có trùng `client_id`, ảnh giả mạo, ảnh người khác, giờ bất thường).
- **Độ khớp mô hình:** cùng một tập ảnh chạy qua ONNX Runtime trên Python và trên iOS; vector phải khớp (cosine > 0.99).
- **Hiệu chỉnh ngưỡng:** đo tỉ lệ nhận đúng và nhận nhầm của `w600k_mbf` trên ảnh thật của nhóm thử để chọn ngưỡng 1:1 riêng.
- **Thủ công trên máy thật:** bật chế độ máy bay, điểm danh vài lượt, tắt chế độ máy bay, kiểm tra các lượt đồng bộ đúng, kể cả khi thoát app giữa chừng.

## 6. Việc để người xây quyết định
- Cách thêm ONNX Runtime vào Xcode project và cấu hình CoreML provider.
- Giá trị ngưỡng cuối cùng sau khi hiệu chỉnh.
- Chi tiết giao diện (có thể dùng lại ý tưởng ống ngắm và con dấu của web).
- Chọn SQLite hay SwiftData cho hàng đợi.

## 7. Rủi ro đã biết
- Mô hình `w600k_mbf` kém R50; ngưỡng phải hiệu chỉnh và kết quả trên máy chỉ là tạm thời.
- Đồng hồ máy có thể bị chỉnh khi offline; chỉ phát hiện được khi đồng bộ.
- Không build được iOS trong môi trường hiện tại, nên phần app chưa được chạy thử cho tới khi có Mac.
- Tự đăng ký không xác minh cho phép giả danh; chấp nhận ở prototype.
