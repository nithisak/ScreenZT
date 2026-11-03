# ขั้นตอนทำต่อ (Windows ไม่มี Mac)

## สิ่งที่มีอยู่ในโปรเจกต์
- เขียนแอป SwiftUI พร้อมหน้าสแกน QR / Join Wi-Fi / Connect / Diagnostic logs แล้ว
- เขียนระบบ TCP listener, PXC handshake, RSA, media protocol, H.264 test animation แล้ว
- Core parser มี 4 tests ผ่านบน Linux Swift 6.2.1
- ยังไม่เคย Build iOS บน Xcode และยังไม่ได้ทดสอบกับจอ Zontes 150X จริง

## ลำดับงานต่อไป
1. สร้าง Repository บน GitHub แล้วอัปโหลดไฟล์ทั้งหมดจากโฟลเดอร์นี้
2. เปิด GitHub Actions → Build iOS Proof of Concept → Run workflow
3. ถ้า CI มี compile error ให้นำข้อความ error มาแก้ทีละจุด (ยังไม่ต้องซื้อสมาชิก Apple)
4. เมื่อ Simulator build ผ่านแล้ว ค่อยจัดการ Code Signing / Provisioning สำหรับติดตั้งบน iPhone จริง
5. ขณะรถจอด: เปิดหน้าจอ QR บนรถ / Scan / Join Wi-Fi / Start PXC / ตรวจสอบ Log
6. ส่งมาเฉพาะ Log ที่ลบข้อมูลส่วนตัวและรหัสผ่านแล้ว จากนั้นจะแก้ให้ตรง Firmware ของรถ
7. ถ้าส่งภาพทดสอบสำเร็จ ค่อยเริ่ม Navigation UI, Offline Maps, media และการปรับพลังงาน

**ข้อจำกัด:** ไม่รับประกันว่าล็อกจอ iPhone แล้วภาพยังไหล เพราะ iOS จำกัด Background Execution

## จุดสำคัญด้านรถ
แอปนี้ส่งเฉพาะภาพทดสอบ ไม่ได้อ่าน RPM/Speed ECU ไม่เปลี่ยน Firmware ไม่แตะระบบรถ
**ทดสอบขณะจอดเท่านั้น**
