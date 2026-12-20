# ChaiNet 復刻版

依《ChaiNet 復刻規格交接文件（2026-12-20）》從零實作的 iOS 網路深度量測 App。
個人自用、未簽署 IPA（自行以個人憑證簽署安裝，不上架 App Store）。

本目錄位於舊 repo `Kongdean2374/ChaiNet-iOS` 的 `rebuild` 分支，與舊版程式碼（repo 根目錄）完全分離，未覆蓋任何舊檔案。

## 設計原則（對應規格鐵律）

- **一鍵全自動**：按下「開始測試」後依序跑完 環境記錄 → 閒置延遲 10s → 下載飽和 60s → 上傳飽和 60s → 彙總，中途不需要任何選擇。
- **零可調參數**：連線數（12 條）、各階段時長、取樣間隔（250ms）、伺服器全部寫死。設定頁只有顯示樣式（外觀主題、圖表顏色）。
- **完整時間序列**：每 250ms 一筆取樣，含速率、當下延遲/抖動、累計流量、ramp-up 標記，完整保留於報告與匯出 CSV。
- **統計不只平均**：下載/上傳/延遲皆給平均、中位數、p5、p95、最大值。

## 量測方法

- 端點：Cloudflare 測速端點（`speed.cloudflare.com` 的 `__down` / `__up` / `__ping` / `meta` / `locations`）。
  該主機為 Anycast，連線自動路由至最近 PoP；實際落點（colo/城市/國家）經 `/meta`（必要時以 `/locations` 對照）記錄於報告，即規格所稱「自動挑選的伺服器」。
- 下載：12 條平行連線反覆下載 25MB 區塊，任務結束立即補發，持續 60 秒；前 3 秒標記為 ramp-up，統計時排除。
- 上傳：12 條平行連線反覆 POST 5MB 不可壓縮隨機資料（4 塊輪替），持續 60 秒；同樣排除 ramp-up。
- 負載延遲：獨立 session 的探針（`__ping`，間隔約 150ms）在飽和期間同步量測，依階段分桶，非事後補測。
- 丟包：Cloudflare 端點不提供 UDP 探針，本版以「負載期間 TCP 探針失敗次數／總次數」估算，報告與匯出檔皆明確標示為估算值及其方法（規格誠實標示條款）。
- 飽和判定（啟發式，報告會標示結果）：穩定段取樣 ≥120 筆（約 30 秒以上）且中位數 ≥ 最大值的 60%，視為有壓到飽和並呈現高原；未達標時報告顯示「本次未達飽和」。
- 熱狀態：測試開始/結束與全程最高熱狀態（`ProcessInfo.thermalState`）皆記錄；曾達 serious 以上時報告顯示發熱警告。
- 射頻參數（RSRP/RSRQ/SNR 等）：iOS 無公開 API，依規格不蒐集、不使用私有 API。

## 畫面

1. 主畫面：開始按鈕、預估流量提示、上次摘要、歷史入口。
2. 測試中：階段與剩餘秒數、即時速率大數字、即時折線圖（Swift Charts）、即時負載延遲、已用流量、取消（取消會保存部分數據並標記未完成）。測試期間螢幕保持喚醒。
3. 報告：下載/上傳時間序列圖（ramp-up 橘色標記）、延遲對比長條圖、完整摘要、環境資訊、發熱/飽和警告，匯出時間序列 CSV＋摘要 CSV＋摘要 JSON（iOS 分享面板）。
4. 歷史：本地保存最近 100 次（Documents/History），可回看報告與重新匯出，支援刪除。

## 流量與時長

全套約 2 分 20 秒。以 1 Gbps 滿速換算約 10–20 GB（主畫面於開始前顯示預估）。

## 建置

- XcodeGen：`cd ChaiNetRebuild && xcodegen generate` 產生 `ChaiNet.xcodeproj`（部署目標 iOS 18，SwiftUI + Swift Charts）。
- CI：`.github/workflows/chainet-rebuild.yml`（位於 repo 根目錄）在推送 `rebuild` 分支時以 macos-15 + 最新穩定 Xcode 無簽署建置，打包未簽署 IPA 為 artifact，並發佈到 Release `chainet-rebuild-latest`。

## 未驗證事項

- 本版僅通過 GitHub Actions 雲端編譯驗證；實機量測行為（Cloudflare 端點回應、飽和曲線、與 Ookla/Cloudflare 網頁版的對照誤差 ≤15%）需在實機安裝後依規格第十節驗收清單逐項核對。
