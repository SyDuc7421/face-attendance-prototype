# Cập nhật mẫu khuôn mặt: thiết kế

Ngày: 2026-12-16. Trạng thái: đã duyệt (hướng A).

## Mục đích
Người dùng không tự đổi khuôn mặt sau lần đăng ký đầu; admin sửa mẫu trên web khi mẫu xấu hoặc sai.

## Các hướng
- **A. Thay cả bộ mẫu (chọn):** không phải lưu ảnh khuôn mặt, dùng được ngay với người đã đăng ký.
- B. Quản lý từng ảnh: phải lưu ảnh khuôn mặt, người cũ không có ảnh để xem.

## Thiết kế
- **App:** tài khoản đã có mẫu thì không còn tab Enroll. Chưa có mẫu thì vẫn đăng ký lần đầu.
- **`POST /api/me/enroll`:** trả 409 nếu đã có mẫu cho điện thoại (vector `mbf`, cùng điều kiện với `has_template`).
- **`POST /api/users/{id}/samples`:** thay toàn bộ vector của người đó trong một transaction. Bộ mới phải qua mọi
  kiểm tra như khi đăng ký; không đạt thì giữ nguyên mẫu cũ. Tên, mật khẩu, lịch sử không đổi.
- **Web, tab Data:** nút "Update face" mở tab Enroll ở chế độ cập nhật, khoá username và tên.

## Để sau
- Vai trò admin: chỉ admin được đăng ký lại khuôn mặt, kể cả trên app.
- Đăng nhập cho trang admin: hiện ai vào được server cũng gọi được các endpoint này.
