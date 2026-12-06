# Chay demo Query Processing tren Docker va luu toan bo output vao thu muc results\
#
#   powershell -ExecutionPolicy Bypass -File .\run_demo.ps1                 # khoi dong container + chay ca hai
#   powershell -ExecutionPolicy Bypass -File .\run_demo.ps1 -Target mssql   # chi MSSQL
#   powershell -ExecutionPolicy Bypass -File .\run_demo.ps1 -Target neo4j   # chi Neo4j
#
# Output: results\mssql_<thoi gian>.txt va results\neo4j_<thoi gian>.txt
#   - MSSQL: STATISTICS IO / TIME cua moi cau (khong co plan do hoa -> dung SSMS / Azure Data Studio de chup plan).
#   - Neo4j: plan PROFILE dang bang (Operator, Estimated Rows, Rows, DB Hits...) + thoi gian moi cau.
# (File nay chi dung ky tu ASCII de Windows PowerShell 5.1 doc dung ma hoa.)

param(
    [ValidateSet('all', 'mssql', 'neo4j')]
    [string]$Target = 'all',
    [string]$MssqlPassword = 'Password_123#',
    [string]$Neo4jPassword = 'password123'
)

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $here
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
New-Item -ItemType Directory -Force (Join-Path $here 'results') | Out-Null

Write-Host '== Khoi dong container (doi den khi healthy) ==' -ForegroundColor Cyan
docker compose up -d --wait
if ($LASTEXITCODE -ne 0) {
    Write-Host 'Khong khoi dong duoc container. Kiem tra Docker Desktop da bat chua, hoac cong 1434/7475/7688 co bi trung khong.' -ForegroundColor Red
    exit 1
}

if ($Target -in @('all', 'mssql')) {
    $file = Join-Path $here "results\mssql_$stamp.txt"
    Write-Host "== MSSQL: chay qp_mssql_demo.sql (khoang 1-3 phut) -> $file ==" -ForegroundColor Cyan
    $sw = [Diagnostics.Stopwatch]::StartNew()
    # -C: tin chung chi tu ky | -I: QUOTED_IDENTIFIER ON (giong SSMS) | -f 65001: UTF-8
    docker exec qpdemo_mssql /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P $MssqlPassword -C -I -f 65001 `
        -i /demo/qp_mssql_demo.sql | Tee-Object -Variable lines
    $lines | Out-File -Encoding utf8 $file
    Write-Host ("MSSQL xong sau {0:N0} giay. Exit code: {1}" -f $sw.Elapsed.TotalSeconds, $LASTEXITCODE) -ForegroundColor Green
}

if ($Target -in @('all', 'neo4j')) {
    $file = Join-Path $here "results\neo4j_$stamp.txt"
    Write-Host "== Neo4j: chay qp_neo4j_demo.cypher (nap du lieu mat vai chuc giay) -> $file ==" -ForegroundColor Cyan
    $sw = [Diagnostics.Stopwatch]::StartNew()
    # --format verbose: in plan PROFILE va dong thoi gian | --fail-at-end: loi 1 cau khong dung ca file
    docker exec qpdemo_neo4j cypher-shell -u neo4j -p $Neo4jPassword --format verbose --fail-at-end `
        -f /demo/qp_neo4j_demo.cypher | Tee-Object -Variable lines
    $lines | Out-File -Encoding utf8 $file
    Write-Host ("Neo4j xong sau {0:N0} giay. Exit code: {1}" -f $sw.Elapsed.TotalSeconds, $LASTEXITCODE) -ForegroundColor Green
}

Write-Host ''
Write-Host 'Xem plan do hoa / chup anh:' -ForegroundColor Cyan
Write-Host '  SSMS / Azure Data Studio : localhost,1434  (sa / Password_123#, Trust server certificate), bam Ctrl+M roi chay tung khoi'
Write-Host '  Neo4j Browser            : http://localhost:7475  (bolt://localhost:7688, neo4j / password123)'
