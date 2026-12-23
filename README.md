# Creator Code

Публичный реестр творческих проектов с поиском, заявлениями и модерируемыми обращениями.

## GitHub Pages

- Source: Deploy from a branch, `main`, `/ (root)`.
- Адрес после включения Pages: https://gossipsa.github.io/creator-code/
- `index.html`, `style.css`, `app.js` — статический интерфейс с отдельной базой Supabase.
- SQL-схема: `supabase/registry.sql`. Авторизация с email/паролем, RLS защищает частные заявления и административные операции. Администратор назначается по UUID подтвержденного пользователя в `registry_private.admins` через SQL Editor. Email-подтверждение и публичный URL авторизации настраиваются в Supabase Auth.
- В публичном JS находится только общедоступный anon API key, без секретных сервисных ключей.

## Старая версия

Первичная версия на ChatGPT Sites (отдельная D1, не синхронизируется с новой): https://creator-code-registry.patientcress6.chatgpt.site

`worker/index.js` и `drizzle/0000_registry.sql` относятся к старой версии.
