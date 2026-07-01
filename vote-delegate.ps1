<#
PowerShell - Delegate Vote (DRep / Abstain / No Confidence) - Cardano Governance (Conway era)
Dùng cardano-cli + Koios API (miễn phí, không cần node local)

TẠI SAO CẦN SCRIPT NÀY:
  Sau Chang hard fork (Conway era), stake rewards vẫn tích lũy bình thường,
  NHƯNG bạn KHÔNG THỂ RÚT (withdraw) rewards nếu stake key chưa delegate vote
  cho một DRep / Abstain / No Confidence.
  Lỗi thường gặp khi rút thưởng mà chưa làm bước này:
    "ConwayWdrlNotDelegatedToDRep" / "credentials must be associated with a DRep"

  Script này KHÔNG phải để bạn tự đăng ký làm DRep (registration certificate) -
  nó chỉ để bạn TRỎ VOTE của stake key đã có tới 1 trong 3 lựa chọn:
    1) Một DRep cụ thể (nhập DRep ID dạng drep1...)
    2) Always Abstain (không tham gia biểu quyết, chỉ cần đủ điều kiện rút thưởng)
    3) Always No Confidence

ĐIỀU KIỆN TRƯỚC KHI CHẠY:
  - Đã chạy manual.ps1 (payment.addr / addr.delegated / stake.vkey ...)
  - Stake key ĐÃ ĐĂNG KÝ trên chain (đã chạy stake-register.ps1 thành công)
  - Có payment.skey + stake.skey (từ stake-register.ps1)

QUY TRÌNH:
  Bước 0 : Kiểm tra môi trường + key files
  Bước 1 : Chọn network + lấy protocol params từ Koios
  Bước 2 : Chọn loại vote (DRep cụ thể / Abstain / No Confidence) + tạo vote-deleg.cert
  Bước 3 : Lấy UTXO trả phí
  Bước 4 : Build & tính phí thủ công
  Bước 5 : Ký giao dịch (payment.skey + stake.skey)
  Bước 6 : Submit qua Koios
#>
param(
    [string]$DRepId,                # vd: -DRepId drep1abcdefgh...
    [switch]$Abstain,                # -Abstain  -> always-abstain
    [switch]$NoConfidence,           # -NoConfidence -> always-no-confidence
    [switch]$ForceManualUTXO
)

try {
    $scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
    if ($scriptPath) { Set-Location -Path $scriptPath }
} catch { }

function Pause-Continue($msg = "Nhấn Enter để tiếp tục") { $null = Read-Host $msg }
function Show-Banner($text, $color = "Cyan") {
    $line = "═" * ($text.Length + 4)
    Write-Host "╔$line╗" -ForegroundColor $color
    Write-Host "║  $text  ║" -ForegroundColor $color
    Write-Host "╚$line╝" -ForegroundColor $color
}

Show-Banner "Cardano - Delegate Vote (DRep / Abstain / No Confidence)"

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
    exit 1
}
Write-Host "✓ cardano-cli: $script:cli" -ForegroundColor Green

if (-not (Test-Path .\stake.vkey)) {
    if (-not (Test-Path .\stake.xsk)) {
        Write-Error "❌ Không có stake.vkey lẫn stake.xsk. Hãy chạy manual.ps1 trước."
        exit 1
    }
    Write-Host "  stake.vkey chưa có, đang convert lại từ stake.xsk..." -ForegroundColor DarkGray
    & $script:cli key convert-cardano-address-key --shelley-stake-key `
        --signing-key-file .\stake.xsk --out-file .\stake.skey
    if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi convert stake signing key."; exit 1 }
    & $script:cli key verification-key `
        --signing-key-file .\stake.skey --verification-key-file .\stake.vkey.extended
    if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi export stake extended vkey."; exit 1 }
    & $script:cli key non-extended-key `
        --extended-verification-key-file .\stake.vkey.extended --verification-key-file .\stake.vkey
    if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi strip stake vkey."; exit 1 }
}

$need = @(".\payment.skey",".\stake.skey",".\stake.vkey")
$miss = $need | Where-Object { -not (Test-Path $_) }
if ($miss) {
    Write-Error "❌ Thiếu file: $($miss -join ', ')"
    Write-Host "   Hãy chạy stake-register.ps1 trước." -ForegroundColor Yellow
    exit 1
}
Write-Host "✓ Đủ key files cần thiết" -ForegroundColor Green
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 1: Chọn network + lấy protocol params từ Koios
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 1: Chọn Network & Protocol Parameters (Koios) ===" -ForegroundColor Yellow

Write-Host "Chọn network:"
Write-Host "  [1] Preprod testnet  (magic=1)"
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

Write-Host "Đang lấy protocol params từ Koios..." -ForegroundColor Cyan
try {
    $epochParams = Invoke-RestMethod -Uri "$($script:koiosBase)/epoch_params?limit=1&order=epoch_no.desc" -Method Get -ErrorAction Stop
} catch {
    Write-Error "❌ Không gọi được Koios: $($_.Exception.Message)"
    exit 1
}
if (-not $epochParams -or $epochParams.Count -eq 0) {
    Write-Error "Koios trả về dữ liệu rỗng."
    exit 1
}
$ep             = $epochParams[0]
$script:minFeeA = [int64]$ep.min_fee_a
$script:minFeeB = [int64]$ep.min_fee_b

Write-Host "✓ Epoch $($ep.epoch_no) params:" -ForegroundColor Green
Write-Host "   min_fee_a : $($script:minFeeA)  (lovelace/byte)"
Write-Host "   min_fee_b : $($script:minFeeB)  (lovelace flat)"
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 2: Chọn loại vote + tạo vote-deleg.cert
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 2: Tạo Vote Delegation Certificate ===" -ForegroundColor Yellow

# Xác định lựa chọn: ưu tiên tham số truyền sẵn, nếu không có gì thì hỏi tương tác
$voteMode = $null   # "drep" | "abstain" | "noconfidence"

if ($Abstain) { $voteMode = "abstain" }
elseif ($NoConfidence) { $voteMode = "noconfidence" }
elseif (-not [string]::IsNullOrWhiteSpace($DRepId)) { $voteMode = "drep" }

if (-not $voteMode) {
    Write-Host "Chọn loại vote delegation:"
    Write-Host "  [1] Delegate cho một DRep cụ thể (nhập DRep ID)"
    Write-Host "  [2] Always Abstain (không tham gia, chỉ cần đủ điều kiện rút thưởng)"
    Write-Host "  [3] Always No Confidence"
    $vc = Read-Host "Nhập lựa chọn (1/2/3, mặc định=1)"
    if ([string]::IsNullOrWhiteSpace($vc)) { $vc = "1" }
    switch ($vc) {
        "2" { $voteMode = "abstain" }
        "3" { $voteMode = "noconfidence" }
        default { $voteMode = "drep" }
    }
}

if ($voteMode -eq "drep" -and [string]::IsNullOrWhiteSpace($DRepId)) {
    Write-Host "  Nhập DRep ID (dạng bech32, bắt đầu bằng 'drep1...')." -ForegroundColor Cyan
    Write-Host "  Tìm DRep trên: https://gov.tools hoặc https://adastat.net/drep" -ForegroundColor DarkGray
    $DRepId = Read-Host "DRep ID (drep1...)"
}

$certArgs = @()
$voteDescription = ""

switch ($voteMode) {
    "drep" {
        $DRepId = $DRepId.Trim()
        if (-not ($DRepId -match '^drep1[a-z0-9]+$')) {
            Write-Error "❌ DRep ID không đúng định dạng bech32 (phải bắt đầu bằng 'drep1')."
            exit 1
        }

        # Xác minh DRep tồn tại trên Koios + lấy hex hash
        # (cardano-cli --drep-key-hash cần dạng HEX, không nhận trực tiếp bech32 "drep1...")
        Write-Host "Đang kiểm tra DRep trên Koios và lấy hex hash..." -ForegroundColor Cyan
        $drepHex = $null
        try {
            $drepInfo = Invoke-RestMethod `
                -Uri "$($script:koiosBase)/drep_info" `
                -Method Post -ContentType "application/json" `
                -Body (ConvertTo-Json @{ _drep_ids = @($DRepId) }) `
                -ErrorAction Stop
            if ($drepInfo -and $drepInfo.Count -gt 0 -and $drepInfo[0].hex) {
                $drepHex  = $drepInfo[0].hex
                $dStatus  = $drepInfo[0].registered
                Write-Host "✓ DRep tồn tại. hex=$drepHex  registered=$dStatus" -ForegroundColor Green
                if ($dStatus -eq $false) {
                    Write-Host "⚠️  DRep này hiện KHÔNG ở trạng thái registered." -ForegroundColor Red
                    $cont = Read-Host "Vẫn muốn tiếp tục? (Y/N, mặc định N)"
                    if (-not ($cont.Trim().ToUpper().StartsWith('Y'))) { exit 1 }
                }
            } else {
                Write-Host "⚠️  Không tìm thấy DRep này trên $networkLabel qua Koios (hoặc thiếu field 'hex')." -ForegroundColor Red
            }
        } catch {
            Write-Host "⚠️  Không gọi được Koios drep_info ($($_.Exception.Message))." -ForegroundColor DarkYellow
        }

        if (-not $drepHex) {
            Write-Host ""
            Write-Host "Không tự lấy được hex hash từ Koios cho DRep ID này." -ForegroundColor Yellow
            Write-Host "  Cách lấy tay: mở https://$(if($networkLabel -match 'Preview'){'preview.'}elseif($networkLabel -match 'Preprod'){'preprod.'})adastat.net/dreps/$DRepId" -ForegroundColor DarkGray
            Write-Host "  hoặc dùng bech32.exe (đi kèm cardano-addresses): echo $DRepId | .\bech32.exe" -ForegroundColor DarkGray
            $drepHex = Read-Host "Nhập hex hash của DRep (56 ký tự hex)"
            $drepHex = $drepHex.Trim()
        }
        if (-not ($drepHex -match '^[0-9a-fA-F]{56}$')) {
            Write-Error "❌ Hex hash không hợp lệ (phải là 56 ký tự hex = 28 byte)."
            exit 1
        }

        $certArgs = @("--drep-key-hash", $drepHex)
        $voteDescription = "DRep $DRepId (hex: $drepHex)"
    }
    "abstain" {
        $certArgs = @("--always-abstain")
        $voteDescription = "Always Abstain"
    }
    "noconfidence" {
        $certArgs = @("--always-no-confidence")
        $voteDescription = "Always No Confidence"
    }
}

& $script:cli conway stake-address vote-delegation-certificate `
    --stake-verification-key-file .\stake.vkey `
    @certArgs `
    --out-file .\vote-deleg.cert
if ($LASTEXITCODE -ne 0) {
    Write-Error "Lỗi tạo vote-deleg.cert. (Nếu cardano-cli báo unknown flag, chạy: $script:cli conway stake-address vote-delegation-certificate --help  để xem tên flag đúng theo version bạn đang dùng)"
    exit 1
}

Write-Host "✓ Đã tạo vote-deleg.cert -> vote delegation: $voteDescription" -ForegroundColor Green
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 3: Lấy UTXO trả phí
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 3: Chọn UTXO Để Trả Phí ===" -ForegroundColor Yellow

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
    try {
        $body     = ConvertTo-Json @{ _addresses = @($paymentAddr) }
        $utxoResp = Invoke-RestMethod `
            -Uri "$($script:koiosBase)/address_utxos" `
            -Method Post -ContentType "application/json" -Body $body `
            -ErrorAction Stop
        Write-Host "  POST OK - nhận $($utxoResp.Count) UTXO" -ForegroundColor DarkGray
    } catch {
        Write-Host "  POST thất bại: $($_.Exception.Message)" -ForegroundColor DarkYellow
        try {
            $encoded  = [uri]::EscapeDataString($paymentAddr)
            $utxoResp = Invoke-RestMethod `
                -Uri "$($script:koiosBase)/address_utxos?_address=$encoded" `
                -Method Get -ErrorAction Stop
            Write-Host "  GET OK - nhận $($utxoResp.Count) UTXO" -ForegroundColor DarkGray
        } catch {
            Write-Host "  GET cũng thất bại: $($_.Exception.Message)" -ForegroundColor Red
            $utxoResp = $null
        }
    }
}

if ($ForceManualUTXO -or -not $utxoResp -or $utxoResp.Count -eq 0) {
    if ($null -ne $utxoResp -and $utxoResp.Count -eq 0) {
        Write-Host "⚠️  Địa chỉ này chưa có UTXO nào." -ForegroundColor Red
    }
    Write-Host "Nhập UTXO thủ công:" -ForegroundColor Yellow
    $txIn       = Read-Host "TxHash#TxIndex  (vd: abc123...#0)"
    $utxoAmount = [int64](Read-Host "Số dư lovelace của UTXO đó")
} else {
    Write-Host "UTXO khả dụng trên địa chỉ này:" -ForegroundColor Green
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
        Write-Host ("  [{0}] {1}  ->  {2} lovelace  ({3} ADA){4}" -f `
            $u.Index, $u.TxIn, $u.Lovelace, $u.ADA, $marker)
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
$needed = 300000   # ước tính đủ trả phí (~0.2 ADA + buffer), không cần deposit
if ($utxoAmount -lt $needed) {
    Write-Error "UTXO chỉ có $utxoAmount lovelace, cần ít nhất ~$needed lovelace để trả phí."
    exit 1
}
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 4: Build giao dịch và tính phí (KHÔNG có deposit)
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 4: Build Giao Dịch & Tính Phí ===" -ForegroundColor Yellow

$placeholderChange = $utxoAmount
if ($placeholderChange -lt 200000) {
    Write-Error "Số dư không đủ."
    exit 1
}

& $script:cli conway transaction build-raw `
    --tx-in $txIn `
    --tx-out "$($paymentAddr)+$($placeholderChange)" `
    --fee 0 `
    --certificate-file .\vote-deleg.cert `
    --out-file .\tx.tmp
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi build tx (bước đo kích thước)."; exit 1 }

$txSizeBytes = (Get-Item .\tx.tmp).Length
$fee = $script:minFeeA * $txSizeBytes + $script:minFeeB + 500   # +500 lovelace buffer

Write-Host "  Kích thước tx   : $txSizeBytes bytes"
Write-Host "  Phí ước tính    : $fee lovelace ($([math]::Round($fee/1000000,4)) ADA)"

$changeOut = $utxoAmount - $fee
if ($changeOut -lt 0) {
    Write-Error "Không đủ ADA trả phí. Cần: $fee lovelace."
    exit 1
}
Write-Host "  Tiền thừa về    : $changeOut lovelace ($([math]::Round($changeOut/1000000,6)) ADA)"

& $script:cli conway transaction build-raw `
    --tx-in $txIn `
    --tx-out "$($paymentAddr)+$($changeOut)" `
    --fee $fee `
    --certificate-file .\vote-deleg.cert `
    --out-file .\tx-vote.raw
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi build tx-vote.raw chính thức."; exit 1 }

Write-Host "✓ Đã tạo tx-vote.raw" -ForegroundColor Green
Write-Host "   tx-in    : $txIn"
Write-Host "   vote     : $voteDescription"
Write-Host "   fee      : $fee lovelace"
Write-Host "   change   : $changeOut lovelace -> $paymentAddr"
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 5: Ký giao dịch
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 5: Ký Giao Dịch ===" -ForegroundColor Yellow
Write-Host "  Vote delegation bắt buộc ký bằng CẢ HAI:" -ForegroundColor Red
Write-Host "    - payment.skey  (chứng minh sở hữu UTXO trả phí)"
Write-Host "    - stake.skey    (chứng minh sở hữu stake key đang delegate vote)"

& $script:cli conway transaction sign `
    --tx-body-file .\tx-vote.raw `
    --signing-key-file .\payment.skey `
    --signing-key-file .\stake.skey `
    @script:networkArgs `
    --out-file .\tx-vote.signed
if ($LASTEXITCODE -ne 0) { Write-Error "Lỗi ký giao dịch."; exit 1 }

Write-Host "✓ Đã tạo tx-vote.signed" -ForegroundColor Green
$txId = & $script:cli conway transaction txid --tx-file .\tx-vote.signed
Write-Host "  TxID: $txId" -ForegroundColor Cyan
Pause-Continue

# ─────────────────────────────────────────────────────────────────────────────
# BƯỚC 6: Submit qua Koios
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "`n=== BƯỚC 6: Submit Giao Dịch Qua Koios ===" -ForegroundColor Yellow

$c = Read-Host "Submit tx-vote.signed lên $networkLabel ngay bây giờ? [Y/N]"
$doSubmit = [string]::IsNullOrWhiteSpace($c) -or $c.Trim().ToUpper().StartsWith('Y')

if ($doSubmit) {
    $txSignedJson = Get-Content .\tx-vote.signed -Raw | ConvertFrom-Json
    $cborHex      = $txSignedJson.cborHex
    if (-not $cborHex) { Write-Error "Không đọc được cborHex."; exit 1 }

    $bytes = [byte[]]::new($cborHex.Length / 2)
    for ($i = 0; $i -lt $cborHex.Length; $i += 2) {
        $bytes[$i / 2] = [Convert]::ToByte($cborHex.Substring($i, 2), 16)
    }

    Write-Host "Đang submit tới Koios ($networkLabel)..." -ForegroundColor Cyan
    try {
        $submitResp = Invoke-WebRequest `
            -Uri "$($script:koiosBase)/submittx" `
            -Method Post -ContentType "application/cbor" -Body $bytes `
            -ErrorAction Stop
        Write-Host "✓ Submit thành công!" -ForegroundColor Green
        Write-Host "  TxID: $txId" -ForegroundColor Cyan
        Write-Host "  Vote delegation: $voteDescription" -ForegroundColor Cyan
        if ($networkLabel -match "Preprod") {
            Write-Host "  https://preprod.cardanoscan.io/transaction/$txId"
        } elseif ($networkLabel -match "Preview") {
            Write-Host "  https://preview.cardanoscan.io/transaction/$txId"
        } else {
            Write-Host "  https://cardanoscan.io/transaction/$txId"
        }
        Write-Host ""
        Write-Host "✓ Sau khi tx này on-chain, bạn có thể rút (withdraw) staking rewards bình thường." -ForegroundColor Green
    } catch {
        $errMsg = $_.Exception.Message
        $errBody = $null
        try { $errBody = [System.Text.Encoding]::UTF8.GetString($_.Exception.Response.GetResponseStream()) } catch {}
        Write-Error "Submit thất bại: $errMsg"
        if ($errBody) { Write-Host "  Chi tiết lỗi từ Koios: $errBody" -ForegroundColor Red }
        Write-Host ""
        Write-Host "  Các lỗi thường gặp:" -ForegroundColor Yellow
        Write-Host "  - 'StakeKeyNotRegistered'  : Stake key CHƯA đăng ký -> chạy stake-register.ps1 trước"
        Write-Host "  - 'BadInputsUTxO'          : UTXO đã dùng rồi"
        Write-Host "  - 'ValueNotConserved'       : Phí/change tính sai (chạy lại script)"
    }
} else {
    Write-Host "Bỏ qua submit. cborHex trong tx-vote.signed, POST lên $koiosBase/submittx sau." -ForegroundColor Yellow
}

Show-Banner "HOÀN TẤT" "Green"
Write-Host "Files tạo ra: vote-deleg.cert, tx-vote.raw, tx-vote.signed" -ForegroundColor Yellow
