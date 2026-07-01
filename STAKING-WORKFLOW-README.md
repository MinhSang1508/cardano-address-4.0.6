# README - Cardano Stake / Delegation / Governance Workflow

Thư mục này là nơi bạn giải nén **cardano-addresses** (repo gốc: `.github`, `browser`, `cbits`, `docs`, `exe`, `flake`, `lib`, `perSystem`, `schemas`, `scripts`, `src`, `static`, `test`, các file `.cabal`, `flake.nix`, `CHANGELOG.md`, `LICENSE`...) và đặt thêm `cardano-cli.exe` + các script PowerShell tự viết để làm việc với Cardano testnet (Preview/Preprod) qua Koios API.

File này chỉ mô tả **các file bạn tự tạo ra trong quá trình làm việc** (key, cert, transaction, script) — không mô tả lại toàn bộ source code của repo cardano-addresses.

> ⚠️ Đổi tên file này thành `STAKING-WORKFLOW-README.md` hoặc để trong thư mục con riêng nếu không muốn đè lên `README.md` gốc của repo cardano-addresses.

---

## 1. Scripts đã viết (PowerShell)

| File | Chức năng |
|---|---|
| `manual.ps1` / `manual1` | Tạo bộ key ban đầu từ mnemonic (`cardano-address`): payment key, stake key, địa chỉ. |
| `stake-register.ps1` | Đăng ký stake address lên chain (tạo `registration.cert`, build/ký/submit tx đăng ký, deposit ~2 ADA). |
| `stake-delegate.ps1` | Ủy thác stake vào một **stake pool** cụ thể (tạo `delegation.cert`, build/ký/submit tx ủy thác). |
| `vote-delegate.ps1` | Delegate **vote** (DRep cụ thể / Always Abstain / Always No Confidence) — điều kiện bắt buộc để **rút được staking rewards** sau Conway/Chang hard fork. Tạo `vote-deleg.cert`. |

Thứ tự chạy chuẩn: `manual.ps1` → `stake-register.ps1` → `stake-delegate.ps1` → `vote-delegate.ps1`.

---

## 2. Key files (SINH RA TỪ manual.ps1 - GIỮ BÍ MẬT)

| File | Ý nghĩa |
|---|---|
| `phrase.prv` | Mnemonic/private phrase gốc. **File quan trọng nhất — mất file này = mất ví.** |
| `root.xsk` | Root extended signing key, derive từ mnemonic. |
| `addr.xsk` / `addr.xvk` | Payment extended signing/verification key (định dạng cardano-address). |
| `stake.xsk` / `stake.xvk` | Stake extended signing/verification key (định dạng cardano-address). |
| `payment.skey` / `payment.vkey` | Payment key đã convert sang định dạng **cardano-cli** (non-extended), dùng để ký tx trả phí. |
| `payment.vkey.extended` | Payment verification key dạng extended trước khi strip — file trung gian, không cần dùng trực tiếp. |
| `stake.skey` / `stake.vkey` | Stake key đã convert sang định dạng **cardano-cli** (non-extended), dùng để ký các certificate liên quan tới stake key. |
| `stake.vkey.extended` | Stake verification key dạng extended trước khi strip — file trung gian. |
| `payment.addr` | Địa chỉ chỉ chứa payment credential (dạng `addr_test1v...`), thường KHÔNG dùng để nhận ADA/UTXO. |
| `addr.delegated` | Địa chỉ đầy đủ (payment + stake credential, dạng `addr_test1q...`) — **địa chỉ thật để nhận ADA và query UTXO**. |
| `stake.addr` | Địa chỉ stake (dạng `stake_test1...`), dùng để tra cứu trạng thái đăng ký/rewards trên explorer. |

🔐 **Không chia sẻ** `phrase.prv`, `root.xsk`, `*.xsk`, `*.skey` với bất kỳ ai. Đây là các file có thể dùng để rút hết ADA trong ví.

---

## 3. Certificate files

| File | Tạo bởi | Nội dung |
|---|---|---|
| `registration.cert` | `stake-register.ps1` | Certificate đăng ký stake address lên chain (đóng deposit ~2 ADA). |
| `delegation.cert` | `stake-delegate.ps1` | Certificate ủy thác stake vào 1 stake pool cụ thể. |
| `vote-deleg.cert` | `vote-delegate.ps1` | Certificate delegate vote cho DRep / Abstain / No Confidence. |

---

## 4. Transaction files (theo từng bước)

Mỗi bước tạo ra 3 loại file: `.tmp` (đo kích thước, fee=0, có thể xoá) → `.raw` (tx chưa ký) → `.signed` (tx đã ký, sẵn sàng submit).

| Bước | Raw | Signed | Ghi chú |
|---|---|---|---|
| Đăng ký stake | `tx.raw` | `tx.signed` | Ký bằng `payment.skey` + `stake.skey`. |
| Ủy thác pool | `tx-deleg.raw` | `tx-deleg.signed` | Ký bằng `payment.skey` + `stake.skey`. |
| Delegate vote | `tx-vote.raw` | `tx-vote.signed` | Ký bằng `payment.skey` + `stake.skey`. |

Các file rời rạc khác thấy trong thư mục (`tx`, `tx-vote`, `stake-delegate`, `stake-register`, `vote-delegate`, `snapshot-converter`, `db-analyser`, `db-synthesiser`, `db-truncater`, `dmq-node`, `tx-generator`...) là **các binary/tool đi kèm bộ cardano-node/cardano-cli** (compiled executables), không phải file bạn tạo ra — có thể bỏ qua nếu bạn chỉ cần workflow đăng ký/ủy thác/vote.

---

## 5. File hỗ trợ khác

| File | Ý nghĩa |
|---|---|
| `protocol_koios.json` | Protocol parameters lấy từ Koios (fee, deposit...) được lưu lại tham khảo. |
| `1-click` | (nếu có) script/launcher nhanh, kiểm tra nội dung trước khi chạy nếu không tự tạo. |

---

## 6. Quy trình tổng quát đã thực hiện

```
1. manual.ps1           -> tạo key (phrase.prv, addr.xsk/xvk, stake.xsk/xvk, addr.delegated, stake.addr...)
2. stake-register.ps1   -> convert key sang .skey/.vkey, tạo registration.cert,
                            build+ký+submit tx đăng ký stake (deposit ~2 ADA)
3. stake-delegate.ps1    -> tạo delegation.cert, build+ký+submit tx ủy thác vào 1 pool
4. vote-delegate.ps1     -> tạo vote-deleg.cert, build+ký+submit tx delegate vote
                            (DRep cụ thể / Abstain / No Confidence)
                            -> điều kiện để RÚT ĐƯỢC staking rewards
```

## 7. Lưu ý an toàn

- Sau khi hoàn tất và không còn thao tác gì thêm trên testnet, nên **xoá hoặc lưu offline** các file `.skey`, `.xsk`, `phrase.prv`, `root.xsk`.
- Các file `.cert`, `.raw`, `.signed`, `.tmp` không chứa private key nên tương đối an toàn để giữ lại làm lịch sử, nhưng **không cần thiết** sau khi tx đã lên chain (có thể xoá `.tmp` ngay, `.raw`/`.signed` giữ lại để đối chiếu nếu cần).
- Đây là workflow **testnet** (Preview/Preprod) — nếu chuyển sang mainnet, cần dùng ADA thật, deposit thật (~2 ADA cho stake, phí tương tự), và cẩn trọng gấp nhiều lần với các file `.skey`/`.xsk`.
