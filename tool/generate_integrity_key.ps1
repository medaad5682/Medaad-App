# 🔒 [المرحلة 1 - بند 1] توليد زوج مفاتيح توقيع المانيفست (ECDSA P-256).
#
# بتشغّله مرة واحدة بس على جهازك (PowerShell 7+):
#     pwsh tool/generate_integrity_key.ps1
#
# هيطبع قيمتين:
#   INTEGRITY_SIGNING_KEY  -> المفتاح الخاص (سرّي جدًا). حطه GitHub Secret بالاسم ده.
#   INTEGRITY_PUBKEY_HEX   -> المفتاح العام (X||Y بـ hex). حطه GitHub Secret بالاسم ده
#                             (هو مش سرّي، لكن بنحطه Secret عشان يفضل في مكان واحد).
#
# ⚠️ ما تحطش المفتاح الخاص في الـ repo، ولا ترفعه في أي مكان تاني، ولا تبعته في شات.
# ⚠️ لو غيّرت الزوج ده، كل الإصدارات القديمة هتفشل في الفحص مع المانيفست الجديد
#    (وده طبيعي: كل إصدار بيتبني بالمفتاح العام اللي وقت بنائه).

$ecdsa = [System.Security.Cryptography.ECDsa]::Create(
    [System.Security.Cryptography.ECCurve]::NamedCurves.nistP256)

$priv = [Convert]::ToBase64String($ecdsa.ExportPkcs8PrivateKey())
$p = $ecdsa.ExportParameters($false)
$pubHex = (($p.Q.X + $p.Q.Y) | ForEach-Object { $_.ToString('x2') }) -join ''

Write-Host ''
Write-Host 'INTEGRITY_SIGNING_KEY (private - SECRET):' -ForegroundColor Yellow
Write-Host $priv
Write-Host ''
Write-Host 'INTEGRITY_PUBKEY_HEX (public):' -ForegroundColor Yellow
Write-Host $pubHex
Write-Host ''
Write-Host 'GitHub: Settings > Secrets and variables > Actions > New repository secret (اتنين secrets).'
$ecdsa.Dispose()
