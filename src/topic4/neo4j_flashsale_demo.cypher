// =====================================================================
// DEMO TRANSACTION (Neo4j) – FLASH SALE: CHỐNG OVERSELLING / LOST UPDATE
// Mô hình đồ thị tương đương với Demo_Product / Demo_Order bên MSSQL:
//
//   (:Buyer {id})-[:PLACED]->(:Order {id, qty, createdAt})-[:FOR]->(:Product {id, stock, initialStock})
//
// Đánh số Kịch bản 1–6 KHỚP với báo cáo (Transactions_Concurrency Control.tex) và mssql_flashsale_demo.sql:
//   KB1 Lost Update (NAIVE)            KB2 Khoá bi quan (LOCK_FIRST)      KB3 Một câu có điều kiện (SINGLE_STMT)
//   KB4 Mức cô lập cao hơn (không có)  KB5 Ràng buộc miền giá trị (không có)   KB6 Atomicity
// Hướng dẫn chụp ảnh từng bước: HUONG_DAN_CHUP_ANH.md
//
// Mở cypher-shell (mỗi terminal A / B / C một lệnh):
//   docker exec -it txdemo_neo4j cypher-shell -u neo4j -p password123      (hoặc: npm run neo4j:shell)
// Neo4j Browser: http://localhost:7474 – KHÔNG hỗ trợ :begin/:commit => kịch bản nhiều bước dùng cypher-shell.
// Nạp phần chạy được (mục 0–2: SETUP + RESET + kiểm chứng) – dùng làm lệnh RESET trước mỗi kịch bản:
//   docker exec txdemo_neo4j cypher-shell -u neo4j -p password123 -f /demo/neo4j_flashsale_demo.cypher
//   (Git Bash: thêm MSYS_NO_PATHCONV=1 phía trước)
// LƯU Ý: cypher-shell nhận lệnh qua pipe/-f chỉ chạy khi đã đọc hết input => không dựng được 2 phiên
// song song bằng script; các kịch bản nhiều terminal phải gõ tay (hoặc dùng chup_anh_kb2_neo4j.mjs cho KB2).
//
// Bất biến kiểm chứng (giống MSSQL):
//      stock (cuối) + SUM(order.qty) = initialStock   VÀ   stock >= 0
//   LOST_UPDATE    stock + đã đặt > ban đầu  (ghi đè lẫn nhau)
//   NEGATIVE_STOCK stock < 0                 (check-then-act trên giá trị cũ)
//   LEAKED_STOCK   stock + đã đặt < ban đầu  (trừ kho mà không có đơn – vi phạm Atomicity)
//
// Neo4j chỉ có mức cô lập READ COMMITTED: đọc KHÔNG lấy khoá, ghi lấy write-lock giữ đến commit.
// Không có REPEATABLE READ / SERIALIZABLE / SNAPSHOT.
// Ràng buộc: bản Community (demo dùng neo4j:5.26-community) CHỈ có UNIQUE; EXISTS / TYPE / KEY cần Enterprise;
// không bản nào có ràng buộc miền giá trị kiểu CHECK (stock >= 0).
//
// Số liệu đo (50 người mua, kho 5, --think 0, --retry 20, lặp 10 – log gốc trong results/):
//   NAIVE        10/10 LOST_UPDATE, oversold 45
//   SINGLE_STMT  10/10 NEGATIVE_STOCK, TB 8,3 đơn / oversold 3,3, TB 339,6 lần deadlock mỗi lần chạy
//   LOCK_FIRST   0/10 bất thường, đúng 5 đơn
// =====================================================================


// ---------------------------------------------------------------------
// 0. SETUP (chạy từng câu riêng; schema và data không được trộn trong 1 giao dịch)
// ---------------------------------------------------------------------
CREATE CONSTRAINT product_id_unique IF NOT EXISTS FOR (p:Product) REQUIRE p.id IS UNIQUE;
CREATE CONSTRAINT buyer_id_unique   IF NOT EXISTS FOR (b:Buyer)   REQUIRE b.id IS UNIQUE;


// ---------------------------------------------------------------------
// 1. RESET (kho còn 1 sản phẩm, 2 người mua) – chạy lại trước MỖI kịch bản
// ---------------------------------------------------------------------
MATCH (o:Order) DETACH DELETE o;
// Xoá hẳn rồi tạo mới (không MERGE) để node không mang trạng thái "dense" từ lần chạy trước
MATCH (p:Product {id: 1}) DETACH DELETE p;
CREATE (:Product {id: 1, name: 'Flash Sale Phone', stock: 1, initialStock: 1});
UNWIND range(1, 2) AS i MERGE (:Buyer {id: i});


// ---------------------------------------------------------------------
// 2. TRUY VẤN KIỂM CHỨNG (dùng sau mỗi kịch bản)
// ---------------------------------------------------------------------
MATCH (p:Product {id: 1})
OPTIONAL MATCH (o:Order)-[:FOR]->(p)
WITH p, count(o) AS orders, coalesce(sum(o.qty), 0) AS units
RETURN p.initialStock AS initial, p.stock AS finalStock, orders, units,
       CASE
         WHEN p.stock + units = p.initialStock AND p.stock >= 0 THEN 'CONSISTENT'
         WHEN p.stock < 0                                         THEN 'NEGATIVE_STOCK'
         WHEN p.stock + units > p.initialStock                    THEN 'LOST_UPDATE'
         ELSE 'LEAKED_STOCK'
       END AS verdict;


// =====================================================================
// CÁC KỊCH BẢN THỦ CÔNG (chú thích – gõ tay trong cypher-shell)
// =====================================================================

// ---------------------------------------------------------------------
// KỊCH BẢN 1 – LOST UPDATE (NAIVE: đọc – tính ở ứng dụng – ghi)   [2 terminal: A, B; C để kiểm chứng]
// ---------------------------------------------------------------------
// (RESET trước)
// Terminal A:
//   :begin
//   MATCH (p:Product {id: 1}) RETURN p.stock;            // -> 1   (đọc, KHÔNG khóa)
//   :param {newStock: 0}                                  // app tính: stock đã đọc (1) - qty (1)
//
// Terminal B:
//   :begin
//   MATCH (p:Product {id: 1}) RETURN p.stock;            // -> 1   (cũng đọc được 1)
//   :param {newStock: 0}                                  // app tính: 1 - 1
//   MATCH (p:Product {id: 1}) MATCH (b:Buyer {id: 2}) SET p.stock = $newStock CREATE (b)-[:PLACED]->(:Order {id: randomUUID(), qty: 1, createdAt: datetime()})-[:FOR]->(p);
//   :commit
//
// Terminal A (sau khi B commit):
//   MATCH (p:Product {id: 1}) MATCH (b:Buyer {id: 1}) SET p.stock = $newStock CREATE (b)-[:PLACED]->(:Order {id: randomUUID(), qty: 1, createdAt: datetime()})-[:FOR]->(p);
//   :commit                                               // ghi đè bằng giá trị tính từ lần đọc cũ
//
// Terminal C – kiểm chứng (mục 2): initial 1, finalStock 0, orders 2 => LOST_UPDATE (oversell 1).
//   [Ảnh báo cáo: Tran_Con_kb1_neo4j.png]
// (Nếu A ghi TRƯỚC khi B commit, A sẽ treo chờ write-lock của B – nhưng vẫn ghi đè giá trị cũ.)
// Tự động, N người mua:  node run_flashsale.mjs --db neo4j --mode NAIVE


// ---------------------------------------------------------------------
// KỊCH BẢN 2 – KHOÁ BI QUAN TƯỜNG MINH (LOCK_FIRST)  => đúng, giao dịch sau bị CHẶN   [A, B, C]
// ---------------------------------------------------------------------
// (RESET trước)
// Terminal A:
//   :begin
//   MATCH (p:Product {id: 1}) SET p._lock = true;        // lấy write-lock trên node Product
//   MATCH (p:Product {id: 1}) RETURN p.stock;            // -> 1
//
// Terminal B:
//   :begin
//   MATCH (p:Product {id: 1}) SET p._lock = true;        // <-- TREO tại đây (đang chờ lock của A)
//
// Terminal C (KHÔNG :begin) – quan sát giao dịch bị chặn  [Ảnh báo cáo: Tran_Con_kb2_neo4j.png]:
//   SHOW TRANSACTIONS YIELD transactionId, currentQuery, status, elapsedTime;
//   // dòng của B: currentQuery = "MATCH (p:Product {id: 1}) SET p._lock = true",
//   //             status = "Blocked by: [neo4j-transaction-<id của A>]"  <=> blocking_session_id bên MSSQL
//   // dòng của A: currentQuery = "" (đang mở giao dịch, không chạy câu nào), status = "Running"
//
// Terminal A:
//   MATCH (p:Product {id: 1}) MATCH (b:Buyer {id: 1}) SET p.stock = p.stock - 1 REMOVE p._lock CREATE (b)-[:PLACED]->(:Order {id: randomUUID(), qty: 1, createdAt: datetime()})-[:FOR]->(p);
//   :commit                                               // B được nhả khóa
//
// Terminal B (đã chạy tiếp):
//   MATCH (p:Product {id: 1}) RETURN p.stock;            // -> 0  (thấy dữ liệu A vừa commit)
//   :rollback                                             // hết hàng => huỷ
//
// Terminal C – kiểm chứng (mục 2): orders 1, finalStock 0 => CONSISTENT.
// Dựng sẵn 3 cửa sổ (A/B qua neo4j-driver, C gọi cypher-shell thật):
//   node chup_anh_kb2_neo4j.mjs reset  ;  ... A  ;  ... B  ;  ... C   (mỗi lệnh một cửa sổ, đúng thứ tự)
// Tự động, N người mua:  node run_flashsale.mjs --db neo4j --mode LOCK_FIRST


// ---------------------------------------------------------------------
// KỊCH BẢN 3 – MỘT CÂU LỆNH CÓ ĐIỀU KIỆN (SINGLE_STMT)  => KHÔNG tương đương UPDATE ... WHERE của MSSQL
// ---------------------------------------------------------------------
// Không có điểm dừng giữa chừng => không tái hiện bằng tay; dùng run_flashsale.mjs. Mỗi giao dịch gồm:
//   MATCH (p:Product {id: $pid}) WHERE p.stock >= $qty SET p.stock = p.stock - $qty RETURN p.stock AS stock;
//   // không có dòng trả về => hết hàng; ngược lại, trong CÙNG giao dịch:
//   MATCH (p:Product {id: $pid}) MATCH (b:Buyer {id: $bid}) CREATE (b)-[:PLACED]->(o:Order {id: randomUUID(), qty: $qty, createdAt: datetime()})-[:FOR]->(p);
//
// (a) Kế hoạch thực thi – WHERE đánh giá TRƯỚC khi lấy khoá ghi  [Ảnh báo cáo: Tran_Con_kb3_1_neo4j.png]
//   Neo4j Browser (tab Plan) hoặc cypher-shell --format verbose:
//   EXPLAIN MATCH (p:Product {id: 1}) WHERE p.stock >= 1 SET p.stock = p.stock - 1 RETURN p.stock;
//   // đọc từ dưới lên: NodeUniqueIndexSeek(Locking) -> Filter (cache[p.stock] >= $autoint_1)
//   //                  -> Eager -> SetProperty (p.stock = p.stock - $autoint_2) -> Eager -> Projection
//
// (b) Lỗi 1 – NEGATIVE_STOCK (check-then-act): nhiều giao dịch vượt qua WHERE bằng giá trị cũ rồi lần lượt
//     lấy khoá và trừ tiếp => tồn kho âm. Lộ ra khi có thử lại:
//   node run_flashsale.mjs --db neo4j --mode SINGLE_STMT --think 0 --buyers 50 --retry 20 --repeat 10
//   // đã đo: 10/10 NEGATIVE_STOCK, TB 8,3 đơn cho 5 sản phẩm (oversold 3,3)
//
// (c) Lỗi 2 – DeadlockDetected trên NODE(Product). Lộ ra khi KHÔNG thử lại  [Ảnh báo cáo: Tran_Con_kb3_2_neo4j.png]:
//   node run_flashsale.mjs --db neo4j --mode SINGLE_STMT --retry 0 --think 0 --buyers 50 --verbose
//   // đã đo: 46/50 giao dịch bị huỷ (92%), chỉ 4 đơn, verdict CONSISTENT (nạn nhân bị rollback)
//   Nguyên nhân (phép thử có đối chứng, chi tiết trong báo cáo):
//   - KHÔNG phải WHERE: chỉ "SET p.stock = p.stock - 1" (không WHERE) đã deadlock 55/60.
//   - Khoá tự động cho direct dependency "p.stock = p.stock - ...": giao dịch đang chờ giữ 3 khoá
//     (activeLockCount) so với 2 khi chờ ở "SET p.stock = 4" (NAIVE) hoặc "SET p._lock = true" (LOCK_FIRST: 0/60).
//   - Giao dịch đang giữ khoá Product, khi tạo quan hệ [:FOR] tới Product, cần đúng khoá mà bên chờ đã giữ
//     => chu trình chờ. Bỏ quan hệ [:FOR]: 0/20 deadlock.
//   - Không do nút "dense": node mới 49/60, node đã dense 50/60.
//   - Bản Community không có db.listLocks / dbms.listActiveLocks => loại tài nguyên cụ thể là suy luận.


// ---------------------------------------------------------------------
// KỊCH BẢN 4 – MỨC CÔ LẬP CAO HƠN (REPEATABLE READ / SNAPSHOT): KHÔNG CÓ TRÊN NEO4J
// ---------------------------------------------------------------------
// Neo4j chỉ có READ COMMITTED; không có lệnh tương đương SET TRANSACTION ISOLATION LEVEL.
// Phương án thay thế duy nhất để chống Lost Update là khoá ghi tường minh trước khi đọc (KỊCH BẢN 2).
// Phía SQL Server: mssql_flashsale_demo.sql – Kịch bản 4 (a) REPEATABLE, lỗi 1205; (b) SNAPSHOT, lỗi 3960.


// ---------------------------------------------------------------------
// KỊCH BẢN 5 – RÀNG BUỘC MIỀN GIÁ TRỊ (CHECK stock >= 0): KHÔNG CÓ TRÊN NEO4J   [đối chứng, tuỳ chọn]
// ---------------------------------------------------------------------
// (RESET trước) – chạy được trong một terminal hoặc Neo4j Browser:
//   SHOW CONSTRAINTS YIELD name, type, entityType, labelsOrTypes, properties;
//   // chỉ có 2 dòng UNIQUENESS (product_id_unique, buyer_id_unique)
//
//   CREATE CONSTRAINT stock_exists IF NOT EXISTS FOR (p:Product) REQUIRE p.stock IS NOT NULL;
//   // -> "Property existence constraint requires Neo4j Enterprise Edition."
//   CREATE CONSTRAINT stock_int IF NOT EXISTS FOR (p:Product) REQUIRE p.stock IS :: INTEGER;
//   // -> "Property type constraint requires Neo4j Enterprise Edition."
//   // (Kể cả Enterprise cũng không có ràng buộc dạng stock >= 0.)
//
//   MATCH (p:Product {id: 1}) SET p.stock = -1 RETURN p.stock;   // -> -1: được CHẤP NHẬN, không lỗi
//   // Kiểm chứng (mục 2): finalStock -1 => NEGATIVE_STOCK
//   // So sánh: cùng thao tác trên SQL Server bị chặn bởi lỗi 547 (CK_Demo_Product_stock).
// => Trên Neo4j, bất biến "tồn kho không âm" chỉ được bảo vệ bằng logic ứng dụng + khoá (KỊCH BẢN 2).
// (RESET lại sau khi thử.)


// ---------------------------------------------------------------------
// KỊCH BẢN 6 – ATOMICITY: sự cố sau khi đã trừ kho   [1 terminal]
// ---------------------------------------------------------------------
// (a) ĐỐI CHỨNG – không có giao dịch tường minh (auto-commit: mỗi câu là 1 giao dịch riêng). RESET trước:
//   MATCH (p:Product {id: 1}) SET p.stock = p.stock - 1 RETURN p.stock;   // -> 0, đã commit ngay
//   // ... *** sự cố ***: ứng dụng sập TRƯỚC khi CREATE Order – không có gì để rollback
// Kiểm chứng (mục 2): initial 1, finalStock 0, orders 0 => LEAKED_STOCK.   [Ảnh báo cáo: Tran_Con_kb6_1_neo4j.png]
//
// (b) CÓ giao dịch tường minh bị huỷ giữa chừng. RESET trước:   [Ảnh báo cáo: Tran_Con_kb6_2_neo4j.png]
//   :begin
//   MATCH (p:Product {id: 1}) SET p.stock = p.stock - 1 RETURN p.stock;   // -> 0 (chỉ thấy trong giao dịch)
//   :rollback                                                            // giả lập sự cố trước khi tạo Order
// Kiểm chứng (mục 2): initial 1, finalStock 1, orders 0 => CONSISTENT (rollback hoàn tác việc trừ kho).
//
// Tự động, N người mua (người thứ 4, 8, 12... gặp sự cố SAU khi trừ kho, giao dịch bị rollback):
//   node run_flashsale.mjs --db neo4j --fail-every 4
//   // đã đo (50 người mua, lặp 10): LOCK_FIRST TB 1,1 giao dịch lỗi, vẫn 5 đơn, tồn 0, 10/10 CONSISTENT
