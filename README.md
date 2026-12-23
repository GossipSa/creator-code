# Creator Code

Публичный реестр творческих проектов с поиском, заявлениями и модерируемыми обращениями.

Сайт: https://creator-code-registry.patientcress6.chatgpt.site

Общий серверный реестр использует Cloudflare D1 (`DB`) и вход через ChatGPT. `ADMIN_EMAIL` задаётся отдельно как секрет среды, никогда в репозитории. Миграция: `drizzle/0000_registry.sql`.

`npm run build` собирает Worker, `npm run validate` проверяет артефакт. GitHub содержит копию исходного кода; публикация выполняется через ChatGPT Sites (не GitHub Pages).
