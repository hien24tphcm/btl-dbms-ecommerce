# Chạy demo Query Processing trên Docker

## Thành phần

| File | Vai trò |
|---|---|
| `docker-compose.yml` | 2 container: `qpdemo_mssql` (SQL Server 2022 Developer) và `qpdemo_neo4j` (Neo4j 5.26 Community). Thư mục này được mount vào `/demo` (chỉ đọc). |
| `run_demo.ps1` | Khởi động container, chạy cả file script và lưu output vào `results\`. |
| `qp_mssql_demo.sql` / `qp_neo4j_demo.cypher` | Script demo (7 kịch bản). |

Cổng được chọn khác với demo Transaction (`txdemo`: 1433/7474/7687) nên hai demo chạy song song được:

| | Địa chỉ | Tài khoản |
|---|---|---|
| SQL Server | `localhost,1434` | `sa` / `Password_123#` (tick *Trust server certificate*) |
| Neo4j Browser | http://localhost:7475, Connect URL `bolt://localhost:7688` | `neo4j` / `password123` |

## Yêu cầu

- Docker Desktop đang chạy (WSL2 backend), cấp cho Docker ít nhất **4 GB RAM** (SQL Server cần tối thiểu 2 GB).
- Lần đầu tải image khoảng 2 GB.

## Cách 1: chạy cả file, lấy số liệu (nhanh)

```powershell
cd "d:\Tai_lieu_hoc\BK_HK261\CO3021 - Hệ Quản trị Cơ sở Dữ Liệu - L01\BTL\demoQerryprocessing"
powershell -ExecutionPolicy Bypass -File .\run_demo.ps1            # cả hai DBMS
powershell -ExecutionPolicy Bypass -File .\run_demo.ps1 -Target neo4j
```

Output nằm ở `results\mssql_<thời gian>.txt` và `results\neo4j_<thời gian>.txt`:
- MSSQL: dòng `Table '...' Scan count ..., logical reads ...` và `CPU time = ... ms, elapsed time = ... ms` của mỗi câu. Mỗi câu chạy 2 lần (`GO 2`), **lấy số của lần 2**.
- Neo4j: bảng plan PROFILE (Operator, Details, Estimated Rows, Rows, DB Hits) và dòng `ready to start consuming query after X ms, results consumed after another Y ms`.

Script tự dọn dữ liệu cũ nên chạy lại bao nhiêu lần cũng được.

## Cách 2: chạy từng khối, chụp plan đồ họa (cho báo cáo)

**SQL Server:** mở `qp_mssql_demo.sql` trong SSMS hoặc Azure Data Studio, kết nối `localhost,1434`, bấm **Ctrl+M** (Include Actual Execution Plan), bôi đen và chạy **từng khối**. Phần 0 (tạo DB + nạp dữ liệu) chạy một lần trước.

**Neo4j:** mở http://localhost:7475, kết nối `bolt://localhost:7688`, chép từng câu vào khung lệnh.
- Các câu có `IN TRANSACTIONS` (dọn dẹp, nạp dữ liệu) phải thêm tiền tố `:auto ` khi chạy trong Browser.
- Hoặc dùng shell tương tác: `docker exec -it qpdemo_neo4j cypher-shell -u neo4j -p password123 --format verbose`

## Ghi vào báo cáo (phần môi trường thí nghiệm)

```powershell
docker exec qpdemo_mssql /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "Password_123#" -C -Q "SELECT @@VERSION; SELECT SERVERPROPERTY('Edition'); SELECT cpu_count FROM sys.dm_os_sys_info"
docker exec qpdemo_neo4j cypher-shell -u neo4j -p password123 "CALL dbms.components() YIELD name, versions, edition"
```

Mặc định mỗi container được cấp 2 CPU (`QP_CPUS`), SQL Server giới hạn 2048 MB, Neo4j heap 1 GB + page cache 512 MB.

## Lỗi thường gặp

| Hiện tượng | Cách xử lý |
|---|---|
| `port is already allocated` | Đổi cổng: `$env:QP_MSSQL_PORT=1435; docker compose up -d` (tương tự `QP_NEO4J_HTTP_PORT`, `QP_NEO4J_BOLT_PORT`). |
| `range of CPUs is from 0.01 to N` | Máy có ít lõi: `$env:QP_CPUS=1; docker compose up -d` |
| Container `qpdemo_mssql` tự tắt | Docker thiếu RAM: tăng bộ nhớ cho Docker Desktop (Settings → Resources). |
| Neo4j báo lỗi cú pháp `CALL (n) {` | Image không phải 5.23+; giữ đúng `neo4j:5.26-community` trong compose. |
| Browser: `A query with 'CALL { ... } IN TRANSACTIONS' can only be executed in an implicit transaction` | Thêm `:auto ` vào đầu câu. |
| cypher-shell in `ready to start consuming query after -590 ms` (số âm) | Sai số đồng hồ của cypher-shell ở câu rất nhanh, không phải lỗi. Bỏ số đó, chạy lại câu để lấy thời gian. |

## Kết quả tham chiếu (để tự kiểm tra)

Hai DBMS phải trả về **cùng kết quả** ở kịch bản 2, 3, 4, 5, 7. Một số giá trị để đối chiếu nhanh:

| Kịch bản | Giá trị đúng |
|---|---|
| Phần 0 | 20 / 200 / 10000 / 20000 / 100000 / 300000, seller 1 có 8000 sản phẩm |
| 3a (top 1) | product 265, together = 1 |
| 4 (dòng đầu) | Category 8, revenue 15872986, items 15219 |
| 6 (DMV) | literal (6b): 20 entry; tham số (6c): 1 entry, usecounts 20 |
| 7 (reachable, k = 1..4) | 22 / 667 / 12503 / 19999 |

Kết quả của lần chạy kiểm thử nằm trong `results\` để so sánh.

## Dừng / xoá

```powershell
docker compose down       # dừng, giữ dữ liệu
docker compose down -v    # dừng và xoá luôn volume dữ liệu
```
