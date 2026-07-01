<#
PowerShell - Tạo & Ký Giao Dịch Đăng Ký Stake Address (Cardano)
Dùng cardano-cli + Koios API (miễn phí, không cần node local, không cần đăng ký)

QUY TRÌNH:
  Bước 0 : Kiểm tra môi trường (cardano-cli + key files từ manual.ps1)
  Bước 1 : Chọn network và lấy protocol params từ Koios
  Bước 2 : Convert key (cardano-address format -> cardano-cli format)
  Bước 3 : Tạo registration.cert
  Bước 4 : Lấy UTXO (tự query Koios, hoặc nhập tay nếu muốn)
  Bước 5 : Build & tính phí thủ công (fee = minFeeA * txSize + minFeeB)
  Bước 6 : Ký giao dịch (payment.skey + stake.skey)
  Bước 7 : Submit qua Koios submit endpoint (KHÔNG cần node local)

YÊU CẦU:
  - cardano-cli.exe đặt cùng thư mục (tải từ https://github.com/IntersectMBO/cardano-node/releases)
  - Đã chạy manual.ps1 -> có: addr.xsk, addr.xvk, stake.xsk, stake.xvk, payment.addr, stake.addr
  - Kết nối internet (để gọi Koios API)
  - Đủ ADA test trên payment.addr (nạp từ faucet: https://docs.cardano.org/cardano-testnets/tools/faucet)

LƯU Ý:
  - key_deposit (đặt cọc đăng ký stake) hiện ~2 ADA trên preprod/preview/mainnet
    nhưng LUÔN lấy số thật từ Koios, không hardcode.
  - Phí tính bằng công thức: fee = minFeeA * byteSize(tx) + minFeeB
    (cùng công thức cardano-cli calculate-min-fee dùng, nhưng không cần node)
  - Script lấy kích thước tx.raw bằng cách đọc file binary sau khi build-raw,
    nên KẾT QUẢ PHÍ RẤT SÁT THỰC TẾ (chênh lệch tối đa vài lovelace).
#>
param(
    [switch]$ForceManualUTXO   # Bỏ qua query Koios UTXO, nhập tay
)

try {
    $scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
    if ($scriptPath) { Set-Location -Path $scriptPath }
} catch { }

function Pause-Continue($msg = "Nhấn Enter để tiếp tục") { $null = Read-Host $msg }
function Prompt-YesNo($msg, $defaultYes = $true) {
    $c = Read-Host "$msg [Y/N]"
    if ([string]::IsNullOrWhiteSpace($c)) { return $defaultYes }
    return $c.Trim().ToUpper().StartsWith('Y')
}
function Show-Banner($text, $color = "Cyan") {
    $line = "═" * ($text.Length + 4)
    Write-Host "╔$line╗" -ForegroundColor $color
    Write-Host "║  $text  ║" -ForegroundColor $color
    Write-Host "╚$line╝" -ForegroundColor $color
}

Show-Banner "Cardano - Đăng Ký Stake Address (Koios + cardano-cli)"

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 0: Kiểm tra cardano-cli và key files
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 0: Kiểm tra môi trường ===" -ForegroundColor Yellow

$cliPaths = @(".\cardano-cli.exe", ".\cardano-cli")
$script:cli = $null
foreach ($p in $cliPaths) {
    if (Test-Path $p) { $script:cli = $p; break }
}
if (-not $script:cli) {
    if (Get-Command cardano-cli -ErrorAction SilentlyContinue) { $script:cli = "cardano-cli" }
}
if (-not $script:cli) {
    Write-Error "❌ Không tìm thấy cardano-cli."
    Write-Host "   Tải tại: https://github.com/IntersectMBO/cardano-node/releases" -ForegroundColor Yellow
    Write-Host "   Giải nén file win64.zip, lấy cardano-cli.exe đặt cùng thư mục script này." -ForegroundColor Yellow
    exit 1
}
Write-Host "✓ cardano-cli: $script:cli" -ForegroundColor Green

$need = @(".\addr.xsk",".\addr.xvk",".\stake.xsk",".\stake.xvk",".\payment.addr",".\stake.addr")
$miss = $need | Where-Object { -not (Test-Path $_) }
if ($miss) {
    Write-Error "❌ Thiếu file: $($miss -join ', ')"
    Write-Host "   Hãy chạy manual.ps1 trước." -ForegroundColor Yellow
    exit 1
}
Write-Host "✓ Đủ key/address files từ manual.ps1" -ForegroundColor Green
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 1: Chọn network + lấy protocol params từ Koios
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 1: Chọn Network & Protocol Parameters (Koios) ===" -ForegroundColor Yellow

Write-Host "Chọn network:"
Write-Host "  [1] Preprod testnet  (magic=1) - khuyên dùng để test"
Write-Host "  [2] Preview testnet  (magic=2)"
Write-Host "  [3] Mainnet"
$netChoice = Read-Host "Nhập lựa chọn (1/2/3, mặc định=1)"
if ([string]::IsNullOrWhiteSpace($netChoice)) { $netChoice = "1" }

switch ($netChoice) {
    "2" {
        $script:networkArgs = @("--testnet-magic","2")
        $script:koiosBase   = "https://preview.koios.rest/api/v1"
        $networkLabel       = "Preview testnet (magic=2)"
    }
    "3" {
        $script:networkArgs = @("--mainnet")
        $script:koiosBase   = "https://api.koios.rest/api/v1"
        $networkLabel       = "Mainnet"
    }
    default {
        $script:networkArgs = @("--testnet-magic","1")
        $script:koiosBase   = "https://preprod.koios.rest/api/v1"
        $networkLabel       = "Preprod testnet (magic=1)"
    }
}
Write-Host "✓ Network: $networkLabel" -ForegroundColor Green

# Gọi Koios epoch_params
Write-Host "Đang lấy protocol params từ Koios..." -ForegroundColor Cyan
try {
    $epochParams = Invoke-RestMethod -Uri "$($script:koiosBase)/epoch_params?limit=1&order=epoch_no.desc" -Method Get -ErrorAction Stop
} catch {
    Write-Error "❌ Không gọi được Koios: $($_.Exception.Message)"
    Write-Host "   Kiểm tra kết nối internet và thử lại." -ForegroundColor Yellow
    exit 1
}
if (-not $epochParams -or $epochParams.Count -eq 0) {
    Write-Error "Koios trả về dữ liệu rỗng."
    exit 1
}
$ep            = $epochParams[0]
$script:deposit = [int64]$ep.key_deposit
$script:minFeeA = [int64]$ep.min_fee_a
$script:minFeeB = [int64]$ep.min_fee_b

Write-Host "✓ Epoch $($ep.epoch_no) params:" -ForegroundColor Green
Write-Host "   key_deposit (stake reg deposit) : $($script:deposit) lovelace ($([math]::Round($script:deposit/1000000,2)) ADA)"
Write-Host "   min_fee_a                       : $($script:minFeeA)  (lovelace/byte)"
Write-Host "   min_fee_b                       : $($script:minFeeB)  (lovelace flat)"
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 2: Convert key format (cardano-address -> cardano-cli)
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 2: Chuyển Đổi Định Dạng Key ===" -ForegroundColor Yellow
Write-Host "  Key từ cardano-address (Bech32/extended) phải convert sang định dạng cardano-cli."

# --- Payment key ---
& $script:cli key convert-cardano-address-key --shelley-payment-key `
    --signing-key-file .\addr.xsk --out-file .\payment.skey
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi convert payment signing key."; exit 1 }

# Export extended vkey tạm, rồi strip thành non-extended
# (cardano-address tạo ra extended key BIP32; cardano-cli cần non-extended ed25519)
& $script:cli key verification-key `
    --signing-key-file .\payment.skey --verification-key-file .\payment.vkey.extended
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi export payment extended vkey."; exit 1 }

& $script:cli key non-extended-key `
    --extended-verification-key-file .\payment.vkey.extended --verification-key-file .\payment.vkey
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi strip payment vkey thành non-extended."; exit 1 }

# --- Stake key ---
& $script:cli key convert-cardano-address-key --shelley-stake-key `
    --signing-key-file .\stake.xsk --out-file .\stake.skey
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi convert stake signing key."; exit 1 }

& $script:cli key verification-key `
    --signing-key-file .\stake.skey --verification-key-file .\stake.vkey.extended
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi export stake extended vkey."; exit 1 }

# Bước quan trọng: stake.vkey phải là StakeVerificationKeyShelley_ed25519 (non-extended)
# nếu không cardano-cli sẽ báo lỗi "TextEnvelope type error: Expected ed25519 Actual bip32"
& $script:cli key non-extended-key `
    --extended-verification-key-file .\stake.vkey.extended --verification-key-file .\stake.vkey
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi strip stake vkey thành non-extended."; exit 1 }

Write-Host "✓ Đã tạo: payment.skey / payment.vkey / stake.skey / stake.vkey (non-extended)" -ForegroundColor Green
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 3: Tạo registration certificate
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 3: Tạo Registration Certificate ===" -ForegroundColor Yellow

& $script:cli conway stake-address registration-certificate `
    --stake-verification-key-file .\stake.vkey `
    --key-reg-deposit-amt $script:deposit `
    --out-file .\registration.cert
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi tạo registration.cert."; exit 1 }

Write-Host "✓ Đã tạo registration.cert" -ForegroundColor Green
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 4: Lấy UTXO (qua Koios hoặc nhập tay)
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 4: Chọn UTXO Để Trả Phí + Deposit ===" -ForegroundColor Yellow

# Ưu tiên dùng addr.delegated (chứa cả payment + stake credential, dạng addr_test1q...)
# vì đây là địa chỉ người dùng thực tế nhận ADA vào.
# payment.addr (dạng addr_test1v... chỉ có payment credential) thường không có UTXO.
if (Test-Path .\addr.delegated) {
    $paymentAddr = (Get-Content .\addr.delegated -Raw).Trim()
    Write-Host "Địa chỉ query UTXO: $paymentAddr  (addr.delegated)" -ForegroundColor Cyan
} else {
    $paymentAddr = (Get-Content .\payment.addr -Raw).Trim()
    Write-Host "Địa chỉ query UTXO: $paymentAddr  (payment.addr)" -ForegroundColor Cyan
}

$txIn       = $null
$utxoAmount = 0
$utxoResp   = $null

if (-not $ForceManualUTXO) {
    Write-Host "Đang query UTXO từ Koios..." -ForegroundColor Cyan
    Write-Host "  URL: $($script:koiosBase)/address_utxos" -ForegroundColor DarkGray

    # Thử POST trước (chuẩn Koios v1)
    try {
        $body     = ConvertTo-Json @{ _addresses = @($paymentAddr) }
        $utxoResp = Invoke-RestMethod `
            -Uri "$($script:koiosBase)/address_utxos" `
            -Method Post `
            -ContentType "application/json" `
            -Body $body `
            -ErrorAction Stop
        Write-Host "  POST OK - nhận $($utxoResp.Count) UTXO" -ForegroundColor DarkGray
    } catch {
        Write-Host "  POST thất bại: $($_.Exception.Message)" -ForegroundColor DarkYellow
        Write-Host "  Thử GET endpoint..." -ForegroundColor DarkGray
        # Fallback: GET với query param
        try {
            $encoded  = [uri]::EscapeDataString($paymentAddr)
            $utxoResp = Invoke-RestMethod `
                -Uri "$($script:koiosBase)/address_utxos?_address=$encoded" `
                -Method Get `
                -ErrorAction Stop
            Write-Host "  GET OK - nhận $($utxoResp.Count) UTXO" -ForegroundColor DarkGray
        } catch {
            Write-Host "  GET cũng thất bại: $($_.Exception.Message)" -ForegroundColor Red
            $utxoResp = $null
        }
    }
}

if ($ForceManualUTXO -or -not $utxoResp -or $utxoResp.Count -eq 0) {
    if ($null -ne $utxoResp -and $utxoResp.Count -eq 0) {
        Write-Host ""
        Write-Host "⚠️  Địa chỉ này chưa có UTXO nào (chưa nạp ADA)." -ForegroundColor Red
        Write-Host "   Nạp tADA tại: https://docs.cardano.org/cardano-testnets/tools/faucet" -ForegroundColor Yellow
        Write-Host "   Chọn đúng mạng, paste địa chỉ payment vào, nhận tADA rồi chờ ~1 phút." -ForegroundColor Yellow
        Write-Host ""
        $null = Read-Host "Sau khi nạp xong, nhấn Enter để nhập UTXO thủ công"
    }
    Write-Host "Nhập UTXO thủ công (lấy từ cardanoscan.io hoặc Koios):" -ForegroundColor Yellow
    $txIn       = Read-Host "TxHash#TxIndex  (vd: abc123...#0)"
    $utxoAmount = [int64](Read-Host "Số dư lovelace của UTXO đó")
} else {
    Write-Host "UTXO khả dụng trên địa chỉ này:" -ForegroundColor Green
    Write-Host ""

    $utxoList = @()
    foreach ($u in $utxoResp) {
        $lov = [int64]$u.value
        $utxoList += [PSCustomObject]@{
            Index    = 0
            TxIn     = "$($u.tx_hash)#$($u.tx_index)"
            Lovelace = $lov
            ADA      = [math]::Round($lov / 1000000, 6)
        }
    }
    $utxoList = $utxoList | Sort-Object Lovelace -Descending
    $idx = 1
    foreach ($u in $utxoList) {
        $u.Index = $idx
        $marker  = if ($idx -eq 1) { "  ← đề xuất (lớn nhất)" } else { "" }
        $color   = if ($idx -eq 1) { "Yellow" } else { "White" }
        Write-Host ("  [{0}] {1}  ->  {2} lovelace  ({3} ADA){4}" -f `
            $u.Index, $u.TxIn, $u.Lovelace, $u.ADA, $marker) -ForegroundColor $color
        $idx++
    }
    Write-Host ""

    if ($utxoList.Count -eq 1) {
        $chosen     = $utxoList[0]
        $txIn       = $chosen.TxIn
        $utxoAmount = $chosen.Lovelace
        Write-Host "→ Tự động chọn UTXO duy nhất: $txIn" -ForegroundColor Green
    } else {
        $pick = Read-Host "Nhập số thứ tự UTXO muốn dùng (Enter = chọn [1] đề xuất)"
        if ([string]::IsNullOrWhiteSpace($pick)) { $pick = "1" }
        $chosen     = $utxoList | Where-Object { $_.Index -eq [int]$pick }
        if (-not $chosen) { Write-Error "Số thứ tự không hợp lệ."; exit 1 }
        $txIn       = $chosen.TxIn
        $utxoAmount = $chosen.Lovelace
    }
}

Write-Host "✓ Sẽ dùng: $txIn  ($utxoAmount lovelace)" -ForegroundColor Green
$needed = $script:deposit + 200000   # deposit + phí ước sơ bộ 0.2 ADA
if ($utxoAmount -lt $needed) {
    Write-Error "UTXO chỉ có $utxoAmount lovelace, cần ít nhất ~$needed lovelace (deposit $($script:deposit) + phí)."
    exit 1
}
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 5: Build giao dịch và tính phí
#
# Cách tính phí KHÔNG cần node:
#   1. Build tx.raw lần 1 với fee=0 (placeholder)
#   2. Đọc kích thước file tx.raw (byte) - đây là kích thước CBOR serialized tx
#   3. fee = minFeeA * byteSize + minFeeB  (công thức Cardano Shelley linear fee)
#   4. Build lại tx.raw lần 2 với fee thật
#
# Ghi chú về độ chính xác:
#   - Lần build đầu (fee=0) kích thước CBOR nhỏ hơn lần build thật khoảng 0-2 byte
#     (vì fee=0 encode nhỏ hơn fee vài trăm nghìn lovelace).
#   - Sai số tối đa: minFeeA * 2 = 44 * 2 = 88 lovelace ~ 0.0001 ADA -> bỏ qua được.
#   - Cộng thêm 500 lovelace buffer để đảm bảo không thiếu phí.
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 5: Build Giao Dịch & Tính Phí ===" -ForegroundColor Yellow

$placeholderChange = $utxoAmount - $script:deposit
if ($placeholderChange -lt 1000000) {
    Write-Error "Số dư không đủ trả deposit. Cần thêm ADA."
    exit 1
}

# Build lần 1: fee=0 để đo kích thước
& $script:cli conway transaction build-raw `
    --tx-in $txIn `
    --tx-out "$($paymentAddr)+$($placeholderChange)" `
    --fee 0 `
    --certificate-file .\registration.cert `
    --out-file .\tx.tmp
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi build tx (bước đo kích thước)."; exit 1 }

$txSizeBytes = (Get-Item .\tx.tmp).Length
$fee = $script:minFeeA * $txSizeBytes + $script:minFeeB + 500   # +500 lovelace buffer

Write-Host "  Kích thước tx   : $txSizeBytes bytes"
Write-Host "  Phí ước tính    : $fee lovelace ($([math]::Round($fee/1000000,4)) ADA)"
Write-Host "  Công thức       : $($script:minFeeA) × $txSizeBytes + $($script:minFeeB) + 500"

$changeOut = $utxoAmount - $script:deposit - $fee
if ($changeOut -lt 0) {
    Write-Error "Không đủ ADA trả cả deposit lẫn phí. Tổng cần: $($script:deposit + $fee) lovelace."
    exit 1
}

Write-Host "  Tiền thừa về    : $changeOut lovelace ($([math]::Round($changeOut/1000000,6)) ADA)"

# Build lần 2: fee thật
& $script:cli conway transaction build-raw `
    --tx-in $txIn `
    --tx-out "$($paymentAddr)+$($changeOut)" `
    --fee $fee `
    --certificate-file .\registration.cert `
    --out-file .\tx.raw
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi build tx.raw chính thức."; exit 1 }

Write-Host "✓ Đã tạo tx.raw" -ForegroundColor Green
Write-Host "   tx-in    : $txIn"
Write-Host "   deposit  : $($script:deposit) lovelace"
Write-Host "   fee      : $fee lovelace"
Write-Host "   change   : $changeOut lovelace -> $paymentAddr"
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 6: Ký giao dịch
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 6: Ký Giao Dịch ===" -ForegroundColor Yellow
Write-Host "  Giao dịch đăng ký stake bắt buộc ký bằng CẢ HAI:" -ForegroundColor Red
Write-Host "    - payment.skey  (chứng minh bạn sở hữu UTXO trả phí)"
Write-Host "    - stake.skey    (chứng minh bạn sở hữu stake key đang đăng ký)"

& $script:cli conway transaction sign `
    --tx-body-file .\tx.raw `
    --signing-key-file .\payment.skey `
    --signing-key-file .\stake.skey `
    @script:networkArgs `
    --out-file .\tx.signed
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi ký giao dịch."; exit 1 }

Write-Host "✓ Đã tạo tx.signed" -ForegroundColor Green

# Hiển thị TxID để tra cứu sau
$txId = & $script:cli conway transaction txid --tx-file .\tx.signed
Write-Host "  TxID: $txId" -ForegroundColor Cyan
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 7: Submit qua Koios (không cần node local)
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 7: Submit Giao Dịch Qua Koios ===" -ForegroundColor Yellow

$doSubmit = Prompt-YesNo "Submit tx.signed lên $networkLabel ngay bây giờ (qua Koios)?" $true

if ($doSubmit) {
    # Koios submit nhận raw CBOR bytes (không phải JSON)
    # Đọc tx.signed (JSON của cardano-cli), lấy field "cborHex", decode sang bytes
    $txSignedJson = Get-Content .\tx.signed -Raw | ConvertFrom-Json
    $cborHex      = $txSignedJson.cborHex
    if (-not $cborHex) {
        Write-Error "Không đọc được cborHex từ tx.signed."
        exit 1
    }

    # Convert hex string -> byte array
    $bytes = [byte[]]::new($cborHex.Length / 2)
    for ($i = 0; $i -lt $cborHex.Length; $i += 2) {
        $bytes[$i / 2] = [Convert]::ToByte($cborHex.Substring($i, 2), 16)
    }

    Write-Host "Đang submit tới Koios ($networkLabel)..." -ForegroundColor Cyan
    try {
        $submitResp = Invoke-WebRequest `
            -Uri "$($script:koiosBase)/submittx" `
            -Method Post `
            -ContentType "application/cbor" `
            -Body $bytes `
            -ErrorAction Stop
        Write-Host "✓ Submit thành công!" -ForegroundColor Green
        Write-Host "  TxID: $txId" -ForegroundColor Cyan
        Write-Host "  Tra cứu trên Cardanoscan:" -ForegroundColor Cyan
        if ($networkLabel -match "Preprod") {
            Write-Host "  https://preprod.cardanoscan.io/transaction/$txId"
        } elseif ($networkLabel -match "Preview") {
            Write-Host "  https://preview.cardanoscan.io/transaction/$txId"
        } else {
            Write-Host "  https://cardanoscan.io/transaction/$txId"
        }
    } catch {
        $errMsg = $_.Exception.Message
        $errBody = $null
        try { $errBody = [System.Text.Encoding]::UTF8.GetString($_.Exception.Response.GetResponseStream()) } catch {}
        Write-Error "Submit thất bại: $errMsg"
        if ($errBody) { Write-Host "  Chi tiết lỗi từ Koios: $errBody" -ForegroundColor Red }
        Write-Host ""
        Write-Host "  Các lỗi thường gặp:" -ForegroundColor Yellow
        Write-Host "  - 'BadInputsUTxO'   : UTXO đã được dùng rồi (đã submit trước đó?)"
        Write-Host "  - 'ValueNotConserved': Phí hoặc change tính sai (chạy lại script)"
        Write-Host "  - 'StakeKeyAlreadyRegistered': Stake key đã đăng ký rồi, không cần đăng ký lại"
    }
} else {
    Write-Host "Bỏ qua submit. Để submit sau, chạy lệnh:" -ForegroundColor Yellow
    Write-Host "  (Lấy cborHex từ tx.signed rồi POST lên $koiosBase/submittx với Content-Type: application/cbor)"
}

# ─────────────────────────────────────────────────────────────────────────────
# Tóm tắt cuối
# ─────────────────────────────────────────────────────────────────────────────
Show-Banner "HOÀN TẤT" "Green"
Write-Host ""
Write-Host "Files tạo ra:" -ForegroundColor Yellow
Write-Host "  📄 registration.cert  - Certificate đăng ký stake"
Write-Host "  📄 tx.raw             - Giao dịch chưa ký"
Write-Host "  📄 tx.signed          - Giao dịch đã ký (CBOR)"
Write-Host "  🔐 payment.skey       - Payment signing key (CLI format)"
Write-Host "  🔐 stake.skey         - Stake signing key (CLI format)"
Write-Host ""
Write-Host "⚠️  Xóa hoặc lưu an toàn các file .skey sau khi dùng xong!" -ForegroundColor Red
