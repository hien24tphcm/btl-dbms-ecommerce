// =====================================================================
// DEMO QUERY PROCESSING (Neo4j) - XU LY TRUY VAN KET NOI NHIEU THUC THE
// Mien ung dung: San TMDT da gian hang. Mo hinh do thi tuong duong voi file MSSQL (cung du lieu tat dinh):
//
//   (:QpUser)-[:PLACED]->(:QpOrder)-[:CONTAINS {qty}]->(:QpProduct)-[:SOLD_BY]->(:QpSeller)
//                                                      (:QpProduct)-[:IN_CATEGORY]->(:QpCategory)
//
// Nhan co tien to "Qp" de KHONG lan voi du lieu cua demo Transaction (Product, Order, Buyer) tren cung
// Neo4j (ban Community chi co 1 database nguoi dung). Neu chay lai demo Transaction thi demo nay khong bi anh huong.
//
// Cach chay
//   - Khoi dong moi truong: "docker compose up -d" trong thu muc nay (xem README_DOCKER.md).
//   - Chay ca file: .\run_demo.ps1 -Target neo4j   (output luu vao results\), hoac cypher-shell trong container.
//     PHAI dung --format verbose de in ke hoach thuc thi va dong thoi gian "ready to start consuming query after ...":
//       docker exec -it qpdemo_neo4j cypher-shell -u neo4j -p password123 --format verbose -f /demo/qp_neo4j_demo.cypher
//     Chep TUNG KHOI vao cypher-shell tuong tac:  docker exec -it qpdemo_neo4j cypher-shell -u neo4j -p password123 --format verbose
//   - Neo4j Browser (http://localhost:7475, Connect URL bolt://localhost:7688): chay tung khoi, Browser ve plan do hoa de chup anh;
//     ban :param duoc ho tro; :begin/:commit thi khong (khong dung o day).
//     LUU Y: cac cau co "CALL (...) { ... } IN TRANSACTIONS" (don dep, nap du lieu) phai them tien to ":auto "
//     khi chay trong Browser (Browser mac dinh boc cau lenh trong transaction tuong minh -> bao loi).
//   - Yeu cau Neo4j >= 5.23 (cu phap CALL (bien) { ... }). Neu ban cu hon: doi "CALL (p) {" thanh "CALL { WITH p".
//
// Quy uoc do
//   - Chay MOI truy van 2 lan, GHI SO LIEU CUA LAN 2 (lan 1 gom ca thoi gian lap plan).
//   - Ghi: "Runtime" o dau plan, toan tu, Estimated Rows, Rows, DB Hits (total database accesses),
//     thoi gian "ready to start consuming ... results consumed ...".
//   - DB Hits va logical reads cua SQL Server la HAI DON VI KHAC NHAU: khong so sanh truc tiep con so giua
//     hai DBMS; so sanh ty le truoc/sau trong tung DBMS va hinh dang plan.
//   - Ban Community dung runtime slotted (xem dong Runtime trong PROFILE); runtime pipelined/parallel
//     theo tai lieu thuoc Enterprise nen khong do duoc o day.
// =====================================================================


// ---------------------------------------------------------------------
// PHAN 0. RANG BUOC + NAP DU LIEU  (chay tung cau; nap khoang vai chuc giay den vai phut)
// ---------------------------------------------------------------------
// Don du lieu cu cua demo nay truoc (de chay lai file nhieu lan khong vi pham rang buoc duy nhat).
// Chi xoa node co nhan bat dau bang "Qp", khong dong den du lieu demo Transaction.
MATCH (n) WHERE any(l IN labels(n) WHERE l STARTS WITH 'Qp')
CALL (n) { DETACH DELETE n } IN TRANSACTIONS OF 10000 ROWS;
DROP INDEX qp_product_sku IF EXISTS;

CREATE CONSTRAINT qp_user_id     IF NOT EXISTS FOR (n:QpUser)     REQUIRE n.id IS UNIQUE;
CREATE CONSTRAINT qp_seller_id   IF NOT EXISTS FOR (n:QpSeller)   REQUIRE n.id IS UNIQUE;
CREATE CONSTRAINT qp_category_id IF NOT EXISTS FOR (n:QpCategory) REQUIRE n.id IS UNIQUE;
CREATE CONSTRAINT qp_product_id  IF NOT EXISTS FOR (n:QpProduct)  REQUIRE n.id IS UNIQUE;
CREATE CONSTRAINT qp_order_id    IF NOT EXISTS FOR (n:QpOrder)    REQUIRE n.id IS UNIQUE;
CALL db.awaitIndexes(300);

UNWIND range(1, 20) AS c
CREATE (:QpCategory {id: c, name: 'Category ' + toString(c)});

UNWIND range(1, 200) AS s
CREATE (:QpSeller {id: s, name: 'Seller ' + toString(s)});

UNWIND range(1, 10000) AS u
CREATE (:QpUser {id: u, name: 'User ' + toString(u)});

// 20.000 san pham; seller 1 giu 40% (lech co chu y), cong thuc giong het file MSSQL
// description ~150-200 ky tu giong cot description ben MSSQL (dong bo kich thuoc du lieu)
WITH reduce(s = '', i IN range(1, 200) | s + '.') AS pad
UNWIND range(1, 20000) AS p
CALL (p, pad) {
  MATCH (s:QpSeller {id: CASE WHEN p % 10 < 4 THEN 1 ELSE (p % 199) + 2 END})
  MATCH (c:QpCategory {id: p % 20 + 1})
  CREATE (pr:QpProduct {id: p,
                        sku: 'SKU-' + right('0000000' + toString(p), 7),
                        name: 'Product ' + toString(p),
                        price: (p * 37) % 1000 + 10,
                        description: 'Mo ta san pham ' + toString(p) + ' ' + left(pad, 150 + p % 50)})
  CREATE (pr)-[:SOLD_BY]->(s)
  CREATE (pr)-[:IN_CATEGORY]->(c)
} IN TRANSACTIONS OF 5000 ROWS;

// 100.000 don, moi don 3 mat hang = 300.000 quan he CONTAINS
UNWIND range(1, 100000) AS o
CALL (o) {
  MATCH (u:QpUser {id: (o * 7919) % 10000 + 1})
  CREATE (od:QpOrder {id: o,
                      status: ['pending', 'paid', 'shipped', 'delivered', 'cancelled'][(o / 7) % 5],   // (o/7): chia nguyen, giong MSSQL
                      order_month: o % 12 + 1})
  CREATE (u)-[:PLACED]->(od)
  // Bam bac hai giong het MSSQL: base = san pham dau, step = buoc nhay rieng cua don (1..9999)
  WITH od, o,
       (o * o * 7919 + o * 104729) % 1000003 % 20000              AS base,
       ((o + 7) * (o + 7) * 31337 + o * 65537) % 999983 % 9999 + 1 AS step
  UNWIND [0, 1, 2] AS k
  MATCH (pr:QpProduct {id: (base + k * step) % 20000 + 1})
  CREATE (od)-[:CONTAINS {qty: (o + k) % 3 + 1}]->(pr)
} IN TRANSACTIONS OF 5000 ROWS;

// Cho planner cap nhat thong ke sau khi nap du lieu (tuong duong UPDATE STATISTICS ... FULLSCAN o MSSQL)
CALL db.prepareForReplanning();

// Kiem tra du lieu (ky vong: Category 20 | Order 100000 | Product 20000 | Seller 200 | User 10000)
MATCH (n) WHERE any(l IN labels(n) WHERE l STARTS WITH 'Qp')
RETURN labels(n)[0] AS label, count(*) AS so_node ORDER BY label;
// Ky vong: PLACED 100000 | CONTAINS 300000 | seller 1 co 8000 san pham
MATCH (:QpUser)-[r:PLACED]->(:QpOrder)          RETURN 'PLACED'   AS rel, count(r) AS so_quan_he
UNION ALL
MATCH (:QpOrder)-[r:CONTAINS]->(:QpProduct)     RETURN 'CONTAINS' AS rel, count(r) AS so_quan_he
UNION ALL
MATCH (:QpProduct)-[r:SOLD_BY]->(:QpSeller {id: 1}) RETURN 'seller 1' AS rel, count(r) AS so_quan_he;


// =====================================================================
// KICH BAN 1 - TRUY VAN DIEM THEO THUOC TINH: CHI MUC QUYET DINH PLAN
// Gia thuyet: khong co chi muc -> quet toan bo node theo nhan; co chi muc -> NodeIndexSeek.
// Tuong ung MSSQL: Clustered Index Scan -> Index Seek.
// ---------------------------------------------------------------------
DROP INDEX qp_product_sku IF EXISTS;
// 1a. CHUA co chi muc tren sku (ky vong: NodeByLabelScan + Filter)
PROFILE MATCH (p:QpProduct {sku: 'SKU-0012345'}) RETURN p.id, p.sku, p.name, p.price;

CREATE INDEX qp_product_sku IF NOT EXISTS FOR (p:QpProduct) ON (p.sku);
CALL db.awaitIndexes(300);
// 1b. DA co chi muc (ky vong: NodeIndexSeek)
PROFILE MATCH (p:QpProduct {sku: 'SKU-0012345'}) RETURN p.id, p.sku, p.name, p.price;


// =====================================================================
// KICH BAN 2 - KET NOI NHIEU THUC THE CO LOC
// "Cac mat hang thuoc don da giao cua khach 4242, kem gian hang va danh muc."
// Ghi: diem neo cua plan (node nao duoc tim bang index seek), cac Expand, vi tri Filter.
// ---------------------------------------------------------------------
PROFILE
MATCH (u:QpUser {id: 4242})-[:PLACED]->(o:QpOrder {status: 'delivered'})-[ci:CONTAINS]->(p:QpProduct)-[:SOLD_BY]->(s:QpSeller),
      (p)-[:IN_CATEGORY]->(c:QpCategory)
RETURN o.id AS order_id, o.status AS status, p.name AS name, ci.qty AS qty, p.price AS price,
       s.name AS seller, c.name AS category
ORDER BY order_id, name;


// =====================================================================
// KICH BAN 3 - TRUY VAN NHIEU BUOC: "MUA CUNG" (2 buoc) VA "KHACH CUNG MUA" (3 buoc)
// Gia thuyet cua tai lieu: duyet theo quan he thuan loi cho Neo4j; khong can tao chi muc cho tung buoc.
// Chi can chi muc de TIM node xuat phat (da co rang buoc duy nhat tren QpProduct.id).
// Ket qua phai TRUNG voi MSSQL (cung ORDER BY, cung du lieu).
// ---------------------------------------------------------------------
// 3a. San pham mua cung san pham 777 (top 10)
PROFILE
MATCH (x:QpProduct {id: 777})<-[:CONTAINS]-(:QpOrder)-[:CONTAINS]->(y:QpProduct)
WHERE y <> x
RETURN y.id AS product_id, count(*) AS together
ORDER BY together DESC, product_id
LIMIT 10;

// 3b. Khach da mua 777 con mua gi trong cac don khac (top 10)
PROFILE
MATCH (x:QpProduct {id: 777})<-[:CONTAINS]-(o1:QpOrder)<-[:PLACED]-(u:QpUser)-[:PLACED]->(o2:QpOrder)-[:CONTAINS]->(y:QpProduct)
WHERE o2 <> o1 AND y <> x
RETURN y.id AS product_id, count(*) AS cnt
ORDER BY cnt DESC, product_id
LIMIT 10;


// =====================================================================
// KICH BAN 4 - TONG HOP TOAN CUC (quet khoi luong lon): DOANH THU THEO DANH MUC
// Gia thuyet cua tai lieu: tong hop lon tren du lieu dang bang thuan loi cho SQL Server.
// Ghi: Runtime, toan tu (Expand, EagerAggregation), tong DB Hits, thoi gian.
// ---------------------------------------------------------------------
// 4a. Mac dinh
PROFILE
MATCH ()-[ci:CONTAINS]->(p:QpProduct)-[:IN_CATEGORY]->(c:QpCategory)
RETURN c.name AS category, sum(ci.qty * p.price) AS revenue, count(*) AS items
ORDER BY revenue DESC;

// 4b. (TUY CHON) thu chon runtime khac. Tren Community co the bi tu choi: LAY CA HAI KET QUA LAM BANG CHUNG.
// CYPHER runtime=pipelined
// PROFILE MATCH ()-[ci:CONTAINS]->(p:QpProduct)-[:IN_CATEGORY]->(c:QpCategory)
// RETURN c.name AS category, sum(ci.qty * p.price) AS revenue, count(*) AS items ORDER BY revenue DESC;


// =====================================================================
// KICH BAN 5 - DU LIEU LECH + THAM SO: PLAN CACHE VA TAI SU DUNG PLAN
// "San pham cua gian hang $sid, 20 san pham dat nhat."  seller 57: ~60 san pham | seller 1: 8.000 san pham.
// Cau hoi: plan co doi theo gia tri tham so khong? Chi phi co thay doi theo do lech khong?
// Tuong ung MSSQL: parameter sniffing / PSP. Ghi lai: plan giong hay khac, DB Hits cua hai gia tri.
// KHONG du doan truoc ket qua: ghi lai dieu quan sat duoc.
// ---------------------------------------------------------------------
CALL db.clearQueryCaches();
:param {sid: 57}
// (a) bien dich lan dau voi seller nho
PROFILE
MATCH (s:QpSeller {id: $sid})<-[:SOLD_BY]-(p:QpProduct)
RETURN p.id AS product_id, p.name AS name, p.price AS price
ORDER BY price DESC, product_id
LIMIT 20;

:param {sid: 1}
// (b) seller lon: dung lai plan trong cache
PROFILE
MATCH (s:QpSeller {id: $sid})<-[:SOLD_BY]-(p:QpProduct)
RETURN p.id AS product_id, p.name AS name, p.price AS price
ORDER BY price DESC, product_id
LIMIT 20;

// (c) seller lon, ep lap plan lai (tuong ung OPTION (RECOMPILE))
CYPHER replan=force
PROFILE
MATCH (s:QpSeller {id: $sid})<-[:SOLD_BY]-(p:QpProduct)
RETURN p.id AS product_id, p.name AS name, p.price AS price
ORDER BY price DESC, product_id
LIMIT 20;


// =====================================================================
// KICH BAN 6 - THAM SO HOA VA TAI SU DUNG PLAN: LITERAL SO VOI THAM SO
// Neo4j tu tham so hoa literal: trong plan, phan Details se hien $autoint_0 / $autostring_1 thay cho gia tri.
// Ghi: (1) Details cua EXPLAIN voi cac literal khac nhau co CUNG dang tham so khong;
//      (2) thoi gian "ready to start consuming query after" cua lan 1 (phai lap plan) so voi cac lan sau.
// Tuong ung MSSQL: 6a (thoi gian compile), 6b (20 plan rieng neu khong tu tham so hoa), 6c (1 plan).
// ---------------------------------------------------------------------
CALL db.clearQueryCaches();
// Lan 1 (khong co trong cache) va lan 2 (cung cau) - so sanh thoi gian "ready to start consuming"
PROFILE MATCH (u:QpUser {id: 1})-[:PLACED]->(o:QpOrder {status: 'paid'})-[:CONTAINS]->(p:QpProduct) RETURN count(*) AS n;
PROFILE MATCH (u:QpUser {id: 1})-[:PLACED]->(o:QpOrder {status: 'paid'})-[:CONTAINS]->(p:QpProduct) RETURN count(*) AS n;
// Doi literal (id 2, 3): xem Details co dang $autoint_0 / $autostring_1 va thoi gian lap plan co giam khong
PROFILE MATCH (u:QpUser {id: 2})-[:PLACED]->(o:QpOrder {status: 'paid'})-[:CONTAINS]->(p:QpProduct) RETURN count(*) AS n;
PROFILE MATCH (u:QpUser {id: 3})-[:PLACED]->(o:QpOrder {status: 'paid'})-[:CONTAINS]->(p:QpProduct) RETURN count(*) AS n;
// Doi KIEU tham so (cung cau, id la chuoi) -> theo tai lieu la entry cache khac (khong khop node, ket qua 0 la binh thuong)
PROFILE MATCH (u:QpUser {id: '1'})-[:PLACED]->(o:QpOrder {status: 'paid'})-[:CONTAINS]->(p:QpProduct) RETURN count(*) AS n;


// =====================================================================
// KICH BAN 7 - DUYET DO SAU THAY DOI (variable-length traversal)
// "Co bao nhieu san pham lien quan toi san pham 777 trong vong k buoc mua cung?"  k = 1..4
// 1 buoc mua cung = 2 quan he CONTAINS (san pham <- don -> san pham) => do dai quan he toi da = 2k.
// Vi CONTAINS chi noi QpOrder - QpProduct, node o do sau chan la san pham; nhan :QpProduct o y loc bo cac don.
// Do dai bien (*1..2k) khong tham so hoa duoc trong Cypher -> moi k mot cau literal.
// Tuong ung MSSQL: 7a recursive CTE (liet ke duong di), 7b BFS theo tang viet bang tay.
// Ghi: reachable (PHAI TRUNG voi 7a/7b MSSQL voi tung k), toan tu duyet trong plan
//      (ky vong VarLengthExpand(Pruning) hoac BFSPruningVarExpand khi chi can DISTINCT y;
//       neu plan van la VarLengthExpand(All) thi ghi lai dung nhu quan sat), DB Hits, thoi gian.
// ---------------------------------------------------------------------
// 7a. Chi can tap node dich khac nhau -> planner co the cat tia trong luc duyet
PROFILE
MATCH (x:QpProduct {id: 777})-[:CONTAINS*1..2]-(y:QpProduct)
WHERE y <> x
WITH DISTINCT y
RETURN 1 AS k, count(y) AS reachable;

PROFILE
MATCH (x:QpProduct {id: 777})-[:CONTAINS*1..4]-(y:QpProduct)
WHERE y <> x
WITH DISTINCT y
RETURN 2 AS k, count(y) AS reachable;

PROFILE
MATCH (x:QpProduct {id: 777})-[:CONTAINS*1..6]-(y:QpProduct)
WHERE y <> x
WITH DISTINCT y
RETURN 3 AS k, count(y) AS reachable;

PROFILE
MATCH (x:QpProduct {id: 777})-[:CONTAINS*1..8]-(y:QpProduct)
WHERE y <> x
WITH DISTINCT y
RETURN 4 AS k, count(y) AS reachable;

// 7b. Doi chung: bat liet ke MOI duong di (count(*) can tung duong) -> khong cat tia duoc, giong recursive CTE.
// So DB Hits / thoi gian voi 7a cung k=3 de thay loi ich cua toan tu cat tia.
// Luu y: Neo4j cam lap lai cung MOT quan he trong mot duong di, nen so_duong_di KHONG bang so_dong_trung_gian
// cua recursive CTE ben MSSQL (CTE cho phep di nguoc lai qua cung don); chi so sanh xu huong tang theo k.
PROFILE
MATCH (x:QpProduct {id: 777})-[:CONTAINS*1..6]-(y:QpProduct)
WHERE y <> x
RETURN 3 AS k, count(*) AS so_duong_di, count(DISTINCT y) AS reachable;


// ---------------------------------------------------------------------
// DON DEP (TUY CHON): xoa toan bo du lieu cua demo nay, khong dong den du lieu demo Transaction
// (Browser: them tien to ":auto ")
// ---------------------------------------------------------------------
// MATCH (n) WHERE any(l IN labels(n) WHERE l STARTS WITH 'Qp')
// CALL (n) { DETACH DELETE n } IN TRANSACTIONS OF 10000 ROWS;
// DROP INDEX qp_product_sku IF EXISTS;
