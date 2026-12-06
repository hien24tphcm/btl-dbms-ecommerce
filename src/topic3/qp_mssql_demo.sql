/* =====================================================================
   DEMO QUERY PROCESSING (MSSQL) - XU LY TRUY VAN KET NOI NHIEU THUC THE
   Mien ung dung: San TMDT da gian hang. CSDL rieng QpDemoDB (khong dung ECommerceDB / TxDemoDB).

   Cach chay
     - Khoi dong moi truong: "docker compose up -d" trong thu muc nay (xem README_DOCKER.md).
     - SSMS / Azure Data Studio: ket noi localhost,1434 (sa / Password_123#, Trust server certificate),
       mo file, bam Ctrl+M (Include Actual Execution Plan), chay TUNG KHOI.
       Ket qua STATISTICS IO / TIME nam o tab Messages; plan o tab Execution plan.
     - Hoac chay ca file trong container: .\run_demo.ps1 -Target mssql   (output luu vao results\), hoac:
       docker exec -it qpdemo_mssql /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "Password_123#" -C -I -f 65001 -i /demo/qp_mssql_demo.sql
       (chay kieu nay chi xem duoc STATISTICS IO/TIME, khong xem duoc plan do hoa)

   Quy uoc do
     - Moi truy van do chay 2 lan bang "GO 2": lan 1 lam nong cache, GHI SO LIEU CUA LAN 2.
     - Ghi: logical reads (STATISTICS IO), CPU/elapsed ms (STATISTICS TIME), cac toan tu trong plan,
       Estimated vs Actual Rows.
     - logical reads (trang 8 KB) va DB Hits cua Neo4j la HAI DON VI KHAC NHAU: khong so sanh truc tiep
       con so giua hai DBMS; so sanh ty le truoc/sau trong tung DBMS va hinh dang plan.

   Mo hinh du lieu (dong nhat voi file Neo4j, sinh bang cong thuc tat dinh nen hai DBMS co dung cung du lieu):
     Categories 20 | Sellers 200 | Users 10.000 | Products 20.000 | Orders 100.000 | OrderItems 300.000
     Lech co chu y: seller 1 co 8.000 san pham (40%), moi seller con lai khoang 60 san pham.
   ===================================================================== */

USE master;
GO
IF DB_ID(N'QpDemoDB') IS NOT NULL
BEGIN
    ALTER DATABASE QpDemoDB SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE QpDemoDB;
END
GO
CREATE DATABASE QpDemoDB;
GO
ALTER DATABASE QpDemoDB SET COMPATIBILITY_LEVEL = 160;   -- SQL Server 2022 (IQP, PSP)
ALTER DATABASE QpDemoDB SET QUERY_STORE = ON;
GO
USE QpDemoDB;
GO

/* ---------------------------------------------------------------------
   PHAN 0. SCHEMA + NAP DU LIEU
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Categories (category_id INT NOT NULL PRIMARY KEY, name NVARCHAR(50) NOT NULL);
CREATE TABLE dbo.Sellers    (seller_id   INT NOT NULL PRIMARY KEY, name NVARCHAR(50) NOT NULL);
CREATE TABLE dbo.Users      (user_id     INT NOT NULL PRIMARY KEY, name NVARCHAR(50) NOT NULL);
CREATE TABLE dbo.Products (
    product_id  INT          NOT NULL PRIMARY KEY,
    sku         VARCHAR(20)  NOT NULL,
    name        NVARCHAR(50) NOT NULL,
    price       INT          NOT NULL,
    seller_id   INT          NOT NULL,
    category_id INT          NOT NULL,
    description NVARCHAR(400) NOT NULL   -- mo ta san pham (~150-200 ky tu): lam hang "rong" nhu thuc te,
                                         -- de quet ca bang dat hon seek + key lookup (can cho kich ban 5)
);
CREATE TABLE dbo.Orders (
    order_id    INT         NOT NULL PRIMARY KEY,
    user_id     INT         NOT NULL,
    status      VARCHAR(12) NOT NULL,
    order_month TINYINT     NOT NULL
);
CREATE TABLE dbo.OrderItems (
    order_id   INT NOT NULL,
    product_id INT NOT NULL,
    qty        INT NOT NULL,
    CONSTRAINT PK_OrderItems PRIMARY KEY (order_id, product_id)
);
-- Chi muc "thuc te" ngay tu dau (cac chi muc khac se duoc tao/xoa trong tung kich ban):
CREATE NONCLUSTERED INDEX IX_Orders_user     ON dbo.Orders(user_id);
CREATE NONCLUSTERED INDEX IX_Products_seller ON dbo.Products(seller_id);
GO

SELECT TOP (100000) CAST(ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS INT) AS n
INTO #n
FROM sys.all_objects a CROSS JOIN sys.all_objects b;
CREATE UNIQUE CLUSTERED INDEX ix_n ON #n(n);

INSERT dbo.Categories SELECT n, N'Category ' + CAST(n AS NVARCHAR(10)) FROM #n WHERE n <= 20;
INSERT dbo.Sellers    SELECT n, N'Seller '   + CAST(n AS NVARCHAR(10)) FROM #n WHERE n <= 200;
INSERT dbo.Users      SELECT n, N'User '     + CAST(n AS NVARCHAR(10)) FROM #n WHERE n <= 10000;

INSERT dbo.Products (product_id, sku, name, price, seller_id, category_id, description)
SELECT n,
       'SKU-' + RIGHT('0000000' + CAST(n AS VARCHAR(10)), 7),
       N'Product ' + CAST(n AS NVARCHAR(10)),
       (n * 37) % 1000 + 10,
       CASE WHEN n % 10 < 4 THEN 1 ELSE (n % 199) + 2 END,   -- seller 1 giu 40% san pham
       n % 20 + 1,
       N'Mo ta san pham ' + CAST(n AS NVARCHAR(10)) + N' ' + REPLICATE(N'.', 150 + n % 50)
FROM #n WHERE n <= 20000;

INSERT dbo.Orders (order_id, user_id, status, order_month)
SELECT n,
       (n * 7919) % 10000 + 1,
       CHOOSE((n / 7) % 5 + 1, 'pending', 'paid', 'shipped', 'delivered', 'cancelled'),   -- (n/7): chia nguyen, trang thai khac nhau giua cac don cua cung khach
       n % 12 + 1
FROM #n;                                                      -- 100.000 don

-- San pham trong don: bam bac hai (gia ngau nhien, tat dinh) de do thi "mua cung" khong co cau truc deu.
--   base = vi tri san pham dau, step = buoc nhay rieng cua tung don (1..9999)
--   => 3 san pham trong 1 don luon khac nhau (k*step khac 0 mod 20000 voi k = 1, 2).
-- Tinh bang BIGINT de khong tran so; cong thuc giong het file Neo4j.
INSERT dbo.OrderItems (order_id, product_id, qty)
SELECT o.n,
       CAST((h.base + k.k * h.step) % 20000 + 1 AS INT),
       (o.n + k.k) % 3 + 1
FROM #n o
CROSS APPLY (SELECT CAST(o.n AS BIGINT) AS b) x
CROSS APPLY (SELECT (x.b * x.b * 7919 + x.b * 104729) % 1000003 % 20000              AS base,
                    ((x.b + 7) * (x.b + 7) * 31337 + x.b * 65537) % 999983 % 9999 + 1 AS step) h
CROSS JOIN (VALUES (0), (1), (2)) k(k);                       -- 3 dong / don = 300.000
DROP TABLE #n;
GO

-- Thong ke day du de optimizer co so lieu tot (cong bang voi viec Neo4j tu thu thap thong ke)
UPDATE STATISTICS dbo.Categories  WITH FULLSCAN;
UPDATE STATISTICS dbo.Sellers     WITH FULLSCAN;
UPDATE STATISTICS dbo.Users       WITH FULLSCAN;
UPDATE STATISTICS dbo.Products    WITH FULLSCAN;
UPDATE STATISTICS dbo.Orders      WITH FULLSCAN;
UPDATE STATISTICS dbo.OrderItems  WITH FULLSCAN;
GO

-- Kiem tra du lieu (ky vong: 20 | 200 | 10000 | 20000 | 100000 | 300000 | 8000)
SELECT (SELECT COUNT(*) FROM dbo.Categories)  AS categories,
       (SELECT COUNT(*) FROM dbo.Sellers)     AS sellers,
       (SELECT COUNT(*) FROM dbo.Users)       AS users,
       (SELECT COUNT(*) FROM dbo.Products)    AS products,
       (SELECT COUNT(*) FROM dbo.Orders)      AS orders,
       (SELECT COUNT(*) FROM dbo.OrderItems)  AS order_items,
       (SELECT COUNT(*) FROM dbo.Products WHERE seller_id = 1) AS products_of_seller_1;
GO

SET STATISTICS IO, TIME ON;
GO

/* =====================================================================
   KICH BAN 1 - TRUY VAN DIEM THEO THUOC TINH: CHI MUC QUYET DINH PLAN
   Gia thuyet: khong co chi muc -> quet het bang; co chi muc -> seek.
   Neo4j tuong ung: NodeByLabelScan + Filter  ->  NodeIndexSeek.
   Ghi: toan tu (Clustered Index Scan / Index Seek + Key Lookup), logical reads, elapsed ms.
   ===================================================================== */
DROP INDEX IF EXISTS IX_Products_sku ON dbo.Products;
GO
-- 1a. CHUA co chi muc tren sku
SELECT product_id, sku, name, price FROM dbo.Products WHERE sku = 'SKU-0012345';
GO 2

CREATE NONCLUSTERED INDEX IX_Products_sku ON dbo.Products(sku);
GO
-- 1b. DA co chi muc tren sku
SELECT product_id, sku, name, price FROM dbo.Products WHERE sku = 'SKU-0012345';
GO 2

/* =====================================================================
   KICH BAN 2 - KET NOI 5 BANG CO LOC (truy van ket noi + dieu kien phuc hop)
   "Cac mat hang thuoc don da giao cua khach 4242, kem gian hang va danh muc."
   Ghi: diem xuat phat cua plan, thu tu join, loai join (Nested Loops / Hash / Merge),
        Estimated vs Actual Rows. Neo4j tuong ung: NodeUniqueIndexSeek + Expand + Filter.
   ===================================================================== */
SELECT o.order_id, o.status, p.name, oi.qty, p.price, s.name AS seller, c.name AS category
FROM dbo.Orders o
JOIN dbo.OrderItems oi ON oi.order_id   = o.order_id
JOIN dbo.Products   p  ON p.product_id  = oi.product_id
JOIN dbo.Sellers    s  ON s.seller_id   = p.seller_id
JOIN dbo.Categories c  ON c.category_id = p.category_id
WHERE o.user_id = 4242 AND o.status = 'delivered'
ORDER BY o.order_id, p.name;
GO 2

/* =====================================================================
   KICH BAN 3 - TRUY VAN NHIEU BUOC: "MUA CUNG" (2 buoc) VA "KHACH CUNG MUA" (3 buoc)
   Gia thuyet cua tai lieu: truy van nhieu buoc quan he thuan loi cho Neo4j (duyet theo con tro quan he,
   khong can chi muc cho moi buoc join). Voi SQL Server, chi muc OrderItems(product_id) la then chot.
   Ghi: 3a/3b (chua co chi muc product_id) so voi 3c/3d (da co): toan tu, logical reads, ms.
   ===================================================================== */
DROP INDEX IF EXISTS IX_OrderItems_product ON dbo.OrderItems;
GO
-- 3a. San pham mua cung san pham 777 (top 10) - CHUA co chi muc product_id
SELECT TOP (10) b.product_id, COUNT(*) AS together
FROM dbo.OrderItems a
JOIN dbo.OrderItems b ON b.order_id = a.order_id AND b.product_id <> a.product_id
WHERE a.product_id = 777
GROUP BY b.product_id
ORDER BY together DESC, b.product_id;
GO 2

-- 3b. Khach da mua 777 con mua gi trong cac don khac (top 10) - CHUA co chi muc product_id
SELECT TOP (10) oi2.product_id, COUNT(*) AS cnt
FROM dbo.OrderItems a
JOIN dbo.Orders     o1  ON o1.order_id = a.order_id
JOIN dbo.Orders     o2  ON o2.user_id  = o1.user_id AND o2.order_id <> o1.order_id
JOIN dbo.OrderItems oi2 ON oi2.order_id = o2.order_id
WHERE a.product_id = 777 AND oi2.product_id <> 777
GROUP BY oi2.product_id
ORDER BY cnt DESC, oi2.product_id;
GO 2

CREATE NONCLUSTERED INDEX IX_OrderItems_product ON dbo.OrderItems(product_id);
GO
-- 3c. Nhu 3a - DA co chi muc product_id
SELECT TOP (10) b.product_id, COUNT(*) AS together
FROM dbo.OrderItems a
JOIN dbo.OrderItems b ON b.order_id = a.order_id AND b.product_id <> a.product_id
WHERE a.product_id = 777
GROUP BY b.product_id
ORDER BY together DESC, b.product_id;
GO 2

-- 3d. Nhu 3b - DA co chi muc product_id
SELECT TOP (10) oi2.product_id, COUNT(*) AS cnt
FROM dbo.OrderItems a
JOIN dbo.Orders     o1  ON o1.order_id = a.order_id
JOIN dbo.Orders     o2  ON o2.user_id  = o1.user_id AND o2.order_id <> o1.order_id
JOIN dbo.OrderItems oi2 ON oi2.order_id = o2.order_id
WHERE a.product_id = 777 AND oi2.product_id <> 777
GROUP BY oi2.product_id
ORDER BY cnt DESC, oi2.product_id;
GO 2
-- Doi chieu ket qua: top 10 cua 3a = 3c va cua 3b = 3d, va phai TRUNG voi ket qua Neo4j (cung ORDER BY, cung du lieu).

/* =====================================================================
   KICH BAN 4 - TONG HOP TOAN CUC (quet khoi luong lon): DOANH THU THEO DANH MUC
   Gia thuyet cua tai lieu: tong hop/join lon tren du lieu bang thuan loi cho SQL Server
   (batch mode, song song). Neo4j tuong ung: Expand + EagerAggregation (slotted tren Community).
   4a mac dinh | 4b MAXDOP 1 (khong song song) | 4c them columnstore (xem Actual Execution Mode = Batch).
   Ghi: co plan song song khong (bieu tuong parallelism), Actual Execution Mode (Row/Batch), CPU va elapsed ms.
   ===================================================================== */
-- 4a. Mac dinh
SELECT c.name AS category, SUM(CAST(oi.qty AS BIGINT) * p.price) AS revenue, COUNT(*) AS items
FROM dbo.OrderItems oi
JOIN dbo.Products   p ON p.product_id  = oi.product_id
JOIN dbo.Categories c ON c.category_id = p.category_id
GROUP BY c.name
ORDER BY revenue DESC;
GO 2

-- 4b. Ep chay tuan tu 1 luong
SELECT c.name AS category, SUM(CAST(oi.qty AS BIGINT) * p.price) AS revenue, COUNT(*) AS items
FROM dbo.OrderItems oi
JOIN dbo.Products   p ON p.product_id  = oi.product_id
JOIN dbo.Categories c ON c.category_id = p.category_id
GROUP BY c.name
ORDER BY revenue DESC
OPTION (MAXDOP 1);
GO 2

-- 4c. Them columnstore tren OrderItems roi chay lai cau 4a
DROP INDEX IF EXISTS NCCI_OrderItems ON dbo.OrderItems;
GO
CREATE NONCLUSTERED COLUMNSTORE INDEX NCCI_OrderItems ON dbo.OrderItems (order_id, product_id, qty);
GO
SELECT c.name AS category, SUM(CAST(oi.qty AS BIGINT) * p.price) AS revenue, COUNT(*) AS items
FROM dbo.OrderItems oi
JOIN dbo.Products   p ON p.product_id  = oi.product_id
JOIN dbo.Categories c ON c.category_id = p.category_id
GROUP BY c.name
ORDER BY revenue DESC;
GO 2
DROP INDEX NCCI_OrderItems ON dbo.OrderItems;   -- tra lai trang thai cho cac kich ban sau
GO

/* =====================================================================
   KICH BAN 5 - DU LIEU LECH + THAM SO: PLAN CACHE VA PARAMETER SNIFFING
   "San pham cua gian hang @sid, 20 san pham dat nhat."  seller 57: ~60 san pham | seller 1: 8.000 san pham.
   Plan tot cho 57 (Index Seek + Key Lookup) co the rat te cho seller 1 (hang nghin Key Lookup),
   neu plan duoc bien dich cho 57 roi tai su dung.
   Ghi: plan va logical reads cua (a) @sid=57 bien dich lan dau, (b) @sid=1 dung lai plan, (c) @sid=1 co RECOMPILE;
        va ket qua DMV (usecounts) cho thay plan duoc tai su dung.
   Phan B tat PSP de thay hanh vi "co dien". PSP chi co tu SQL Server 2022 / compat 160;
   ket qua thuc te co the khac (PSP chi kich hoat voi mot so dang truy van): CU GHI LAI DIEU QUAN SAT DUOC.
   ===================================================================== */
ALTER DATABASE SCOPED CONFIGURATION CLEAR PROCEDURE_CACHE;   -- chi xoa plan cache cua QpDemoDB
GO
-- Phan A: cau hinh mac dinh (PSP bat o compat 160)
DECLARE @sql NVARCHAR(MAX) = N'/*qp5*/ SELECT TOP (20) product_id, name, price FROM dbo.Products WHERE seller_id = @sid ORDER BY price DESC, product_id;';
EXEC sp_executesql @sql, N'@sid INT', @sid = 57;   -- (a) bien dich lan dau voi seller nho
EXEC sp_executesql @sql, N'@sid INT', @sid = 1;    -- (b) seller lon: dung lai plan?
GO
SELECT cp.usecounts, cp.cacheobjtype, LEFT(st.text, 110) AS sql_text
FROM sys.dm_exec_cached_plans cp
CROSS APPLY sys.dm_exec_sql_text(cp.plan_handle) st
WHERE st.text LIKE N'%qp5%' AND st.text NOT LIKE N'%dm_exec_cached_plans%' AND cp.cacheobjtype = N'Compiled Plan'
  AND cp.objtype = N'Prepared';   -- bo batch ngoai (Adhoc) vi no cung chua chuoi '/*qp5*/' trong bien @sql
GO
DECLARE @sql NVARCHAR(MAX) = N'/*qp5r*/ SELECT TOP (20) product_id, name, price FROM dbo.Products WHERE seller_id = @sid ORDER BY price DESC, product_id OPTION (RECOMPILE);';
EXEC sp_executesql @sql, N'@sid INT', @sid = 1;    -- (c) seller lon, bien dich rieng cho gia tri nay
GO

-- Phan B: tat PSP de quan sat parameter sniffing co dien (bo qua neu lenh khong duoc ho tro)
ALTER DATABASE SCOPED CONFIGURATION SET PARAMETER_SENSITIVE_PLAN_OPTIMIZATION = OFF;
ALTER DATABASE SCOPED CONFIGURATION CLEAR PROCEDURE_CACHE;
GO
DECLARE @sql NVARCHAR(MAX) = N'/*qp5b*/ SELECT TOP (20) product_id, name, price FROM dbo.Products WHERE seller_id = @sid ORDER BY price DESC, product_id;';
EXEC sp_executesql @sql, N'@sid INT', @sid = 57;
EXEC sp_executesql @sql, N'@sid INT', @sid = 1;
GO
ALTER DATABASE SCOPED CONFIGURATION SET PARAMETER_SENSITIVE_PLAN_OPTIMIZATION = ON;   -- tra lai mac dinh
GO

/* =====================================================================
   KICH BAN 6 - THAM SO HOA VA TAI SU DUNG PLAN: LITERAL SO VOI THAM SO
   6a: cung mot cau lenh chay 2 lan: thoi gian compile lan 1 so voi lan 2 ("SQL Server parse and compile time").
   6b: 20 cau giong het nhau chi khac gia tri literal -> co bao nhieu plan trong cache?
   6c: cung 20 gia tri nhung qua sp_executesql co tham so -> 1 plan, usecounts = 20.
   Neu 6b chi cho 1 entry thi truy van da duoc Simple Parameterization/plan don gian: ghi lai quan sat.
   Neo4j tuong ung: tu tham so hoa literal ($autoint_0, $autostring_1): xem file Cypher.
   ===================================================================== */
ALTER DATABASE SCOPED CONFIGURATION CLEAR PROCEDURE_CACHE;
GO
-- 6a. Chay 2 lan cung mot cau lenh (xem dong "parse and compile time" cua lan 1 va lan 2)
SELECT COUNT(*) AS n
FROM dbo.Orders o
JOIN dbo.OrderItems oi ON oi.order_id = o.order_id
JOIN dbo.Products   p  ON p.product_id = oi.product_id
WHERE o.user_id = 1 AND o.status = 'paid';
GO 2

-- 6b. 20 cau chi khac literal
SET STATISTICS IO, TIME OFF;
GO
DECLARE @i INT = 1, @sql NVARCHAR(MAX);
WHILE @i <= 20
BEGIN
    SET @sql = N'/*qp6_literal*/ SELECT COUNT(*) FROM dbo.Orders o JOIN dbo.OrderItems oi ON oi.order_id = o.order_id '
             + N'JOIN dbo.Products p ON p.product_id = oi.product_id WHERE o.user_id = ' + CAST(@i AS NVARCHAR(10))
             + N' AND o.status = ''paid'';';
    EXEC (@sql);
    SET @i += 1;
END
GO
-- 6c. 20 gia tri qua tham so
DECLARE @i INT = 1, @sql NVARCHAR(MAX) =
    N'/*qp6_param*/ SELECT COUNT(*) FROM dbo.Orders o JOIN dbo.OrderItems oi ON oi.order_id = o.order_id '
  + N'JOIN dbo.Products p ON p.product_id = oi.product_id WHERE o.user_id = @uid AND o.status = ''paid'';';
WHILE @i <= 20
BEGIN
    EXEC sp_executesql @sql, N'@uid INT', @uid = @i;
    SET @i += 1;
END
GO
SELECT CASE WHEN st.text LIKE N'%qp6_literal%' THEN 'literal (6b)' ELSE 'tham so (6c)' END AS kieu,
       COUNT(*) AS so_entry_trong_cache, SUM(cp.usecounts) AS tong_usecounts
FROM sys.dm_exec_cached_plans cp
CROSS APPLY sys.dm_exec_sql_text(cp.plan_handle) st
WHERE (st.text LIKE N'%qp6_literal%' OR st.text LIKE N'%qp6_param%')
  AND st.text NOT LIKE N'%dm_exec_cached_plans%' AND cp.cacheobjtype = N'Compiled Plan'
  AND st.text NOT LIKE N'%WHILE @i%'   -- bo 2 batch ngoai (vong WHILE) vi chung chua chuoi '/*qp6_...*/' trong bien @sql
GROUP BY CASE WHEN st.text LIKE N'%qp6_literal%' THEN 'literal (6b)' ELSE 'tham so (6c)' END;
-- Ky vong: literal (6b) = 20 entry, moi entry usecounts 1 | tham so (6c) = 1 entry, usecounts 20.
GO

/* =====================================================================
   KICH BAN 7 - DUYET DO SAU THAY DOI (variable-length traversal)
   "Co bao nhieu san pham lien quan toi san pham 777 trong vong k buoc mua cung?"  k = 1..4
   1 buoc mua cung = (san pham)<-OrderItems-(don)-OrderItems->(san pham khac).
   Moi san pham nam trong trung binh 15 don, moi don co 2 san pham khac -> he so phan nhanh ~30 / buoc:
     so DUONG DI tang theo ~30^k (k=4: ~810.000), con so SAN PHAM khac nhau bi chan tren boi 20.000.
   Gia thuyet cua tai lieu: duyet nhieu buoc / duong di thuan loi cho Neo4j.
     7a. Recursive CTE (cach viet tu nhien trong SQL). SQL Server KHONG cho DISTINCT / GROUP BY trong phan
         de quy -> phai liet ke MOI duong di roi moi loai trung o cuoi -> chi phi tang theo so duong di.
     7b. BFS theo tung tang bang bang tam + NOT EXISTS (cach toi uu viet bang tay): moi san pham chi tham 1 lan.
   Neo4j tuong ung: [:CONTAINS*1..2k] + DISTINCT -> planner co the tu dung toan tu VarLengthExpand(Pruning)
     / BFSPruningVarExpand (tu loai trung trong luc duyet, khong can viet BFS bang tay).
   Can chi muc IX_OrderItems_product (da tao o kich ban 3).
   Ghi: reachable (7a, 7b va Neo4j PHAI TRUNG nhau voi moi k), logical reads, CPU/elapsed ms theo k;
        voi 7a: toan tu Index Spool / Table Spool cua recursive CTE va Actual Rows tren spool (= so duong di).
   ===================================================================== */
SET STATISTICS IO, TIME ON;   -- 6b da tat thong ke, bat lai cho kich ban nay
GO
-- 7a. Recursive CTE, k = 1..4 (k = 4 co the mat vai giay)
WITH r AS (
    SELECT CAST(777 AS INT) AS product_id, 0 AS depth
    UNION ALL
    SELECT b.product_id, r.depth + 1
    FROM r
    JOIN dbo.OrderItems a ON a.product_id = r.product_id
    JOIN dbo.OrderItems b ON b.order_id = a.order_id AND b.product_id <> a.product_id
    WHERE r.depth < 1
)
SELECT 1 AS k, COUNT(DISTINCT product_id) AS reachable, COUNT(*) AS so_dong_trung_gian
FROM r WHERE product_id <> 777 OPTION (MAXRECURSION 0);
GO 2

WITH r AS (
    SELECT CAST(777 AS INT) AS product_id, 0 AS depth
    UNION ALL
    SELECT b.product_id, r.depth + 1
    FROM r
    JOIN dbo.OrderItems a ON a.product_id = r.product_id
    JOIN dbo.OrderItems b ON b.order_id = a.order_id AND b.product_id <> a.product_id
    WHERE r.depth < 2
)
SELECT 2 AS k, COUNT(DISTINCT product_id) AS reachable, COUNT(*) AS so_dong_trung_gian
FROM r WHERE product_id <> 777 OPTION (MAXRECURSION 0);
GO 2

WITH r AS (
    SELECT CAST(777 AS INT) AS product_id, 0 AS depth
    UNION ALL
    SELECT b.product_id, r.depth + 1
    FROM r
    JOIN dbo.OrderItems a ON a.product_id = r.product_id
    JOIN dbo.OrderItems b ON b.order_id = a.order_id AND b.product_id <> a.product_id
    WHERE r.depth < 3
)
SELECT 3 AS k, COUNT(DISTINCT product_id) AS reachable, COUNT(*) AS so_dong_trung_gian
FROM r WHERE product_id <> 777 OPTION (MAXRECURSION 0);
GO 2

WITH r AS (
    SELECT CAST(777 AS INT) AS product_id, 0 AS depth
    UNION ALL
    SELECT b.product_id, r.depth + 1
    FROM r
    JOIN dbo.OrderItems a ON a.product_id = r.product_id
    JOIN dbo.OrderItems b ON b.order_id = a.order_id AND b.product_id <> a.product_id
    WHERE r.depth < 4
)
SELECT 4 AS k, COUNT(DISTINCT product_id) AS reachable, COUNT(*) AS so_dong_trung_gian
FROM r WHERE product_id <> 777 OPTION (MAXRECURSION 0);
GO 2

-- 7b. BFS theo tang: moi vong chi mo rong "bien" (frontier) moi, san pham da tham bi loai bang NOT EXISTS.
CREATE OR ALTER PROCEDURE dbo.qp_ReachableWithinK @start INT, @k INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @d INT = 0, @t0 DATETIME2 = SYSDATETIME();
    CREATE TABLE #visited (product_id INT NOT NULL PRIMARY KEY, depth INT NOT NULL);
    INSERT #visited (product_id, depth) VALUES (@start, 0);
    WHILE @d < @k
    BEGIN
        INSERT #visited (product_id, depth)
        SELECT DISTINCT b.product_id, @d + 1
        FROM #visited v
        JOIN dbo.OrderItems a ON a.product_id = v.product_id
        JOIN dbo.OrderItems b ON b.order_id   = a.order_id
        WHERE v.depth = @d
          AND NOT EXISTS (SELECT 1 FROM #visited x WHERE x.product_id = b.product_id);
        IF @@ROWCOUNT = 0 BREAK;   -- da duyet het thanh phan lien thong
        SET @d += 1;
    END
    SELECT @k AS k, COUNT(*) - 1 AS reachable,
           DATEDIFF(MICROSECOND, @t0, SYSDATETIME()) / 1000.0 AS elapsed_ms   -- tong thoi gian ca vong lap
    FROM #visited;
END
GO
-- Logical reads cua 7b = TONG cac dong "Table 'OrderItems' ... logical reads" trong tab Messages cua moi lan EXEC.
EXEC dbo.qp_ReachableWithinK @start = 777, @k = 1;
GO 2
EXEC dbo.qp_ReachableWithinK @start = 777, @k = 2;
GO 2
EXEC dbo.qp_ReachableWithinK @start = 777, @k = 3;
GO 2
EXEC dbo.qp_ReachableWithinK @start = 777, @k = 4;
GO 2
-- Doi chieu: reachable cua 7a = 7b = Neo4j (7a) voi tung k. so_dong_trung_gian (7a) cho thay so duong di bi liet ke.

SET STATISTICS IO, TIME OFF;
GO
-- Don dep (tuy chon): DROP DATABASE QpDemoDB;
