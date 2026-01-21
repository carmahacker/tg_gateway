Telegram Gateway (PowerShell)

HTTP-шлюз для отправки сообщений в Telegram через Bot API.
Работает под Windows, написан на PowerShell 5.1+, принимает сообщения по HTTP и отправляет их в Telegram с поддержкой HTML-разметки, пароля на сообщение и тем (thread_id).

Возможности

📡 HTTP API (POST /send)

🔐 Пароль на каждое сообщение

🎨 Поддержка parse_mode=HTML (красивое форматирование в Telegram)

🧵 Отправка в темы супергрупп (message_thread_id)

⚙️ Конфигурация через conf.env

🩺 Healthcheck (GET /health)

🔁 Повторы при временных сетевых ошибках

🪟 Нативно для Windows (без зависимостей)

Требования

Windows

PowerShell 5.1 или новее

Доступ в интернет к api.telegram.org

Telegram-бот с правом писать в нужный чат/группу

Установка

Склонировать репозиторий:

git clone https://github.com/your-org/telegram-gateway-ps.git
cd telegram-gateway-ps


Создать файл конфигурации conf.env в папке со скриптом.

Конфигурация (conf.env)
# Telegram
TG_TOKEN=123456789:AAxxxxxxxxxxxxxxxxxxxxxxxx
TG_CHAT_ID=-1001234567890
TG_PASSWORD=MyStrongPassword

# Опционально
TG_THREAD_ID=0
SERVER_PORT=11111
MAX_BODY_BYTES=262144
DISABLE_WEB_PAGE_PREVIEW=true

Параметры
Переменная	Обязательная	Описание
TG_TOKEN	✅	Токен Telegram-бота
TG_CHAT_ID	✅	ID чата / супергруппы
TG_PASSWORD	✅	Пароль для отправки сообщений
TG_THREAD_ID	❌	ID темы (для супергрупп с темами)
SERVER_PORT	❌	Порт HTTP-сервиса (по умолчанию 11111)
MAX_BODY_BYTES	❌	Максимальный размер тела запроса
DISABLE_WEB_PAGE_PREVIEW	❌	Отключить превью ссылок
Запуск

⚠️ Важно: для прослушивания http://+:PORT/ PowerShell должен быть запущен от имени администратора.

powershell.exe -ExecutionPolicy Bypass -File .\telegram-gateway.ps1


После запуска:

Telegram Gateway started on http://0.0.0.0:11111/
Endpoints: POST /send, GET /health

API
Healthcheck
GET /health


Ответ:

{ "ok": true }

Отправка сообщения
POST /send
Content-Type: application/json

Тело запроса
{
  "password": "MyStrongPassword",
  "text": "<b>Hello</b> <i>Telegram</i>",
  "thread_id": 12345,
  "disable_web_page_preview": true
}

Поля
Поле	Обязательное	Описание
password	✅	Пароль из conf.env
text	✅	HTML-текст сообщения
thread_id	❌	ID темы (переопределяет TG_THREAD_ID)
disable_web_page_preview	❌	Управление превью ссылок
Примеры использования (PowerShell)
Простое сообщение
$body = @{
  password = "MyStrongPassword"
  text = "<b>Service OK</b>`n<i>Everything works</i>"
} | ConvertTo-Json

Invoke-RestMethod `
  -Method Post `
  -Uri "http://127.0.0.1:11111/send" `
  -ContentType "application/json; charset=utf-8" `
  -Body $body

Сообщение с код-блоком (рекомендуемый формат)
$body = @{
  password = "MyStrongPassword"
  text = "<b>Backup success</b>`nLast files:`n<pre><code>file1.backup`nfile2.backup</code></pre>"
} | ConvertTo-Json

Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:11111/send" -ContentType "application/json; charset=utf-8" -Body $body

Отправка в тему (thread)
$body = @{
  password = "MyStrongPassword"
  thread_id = 12345
  text = "<b>Message to topic</b>"
} | ConvertTo-Json

Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:11111/send" -ContentType "application/json; charset=utf-8" -Body $body

Форматирование HTML (Telegram)

Поддерживается ограниченный HTML. Рекомендуемые теги:

<b>, <strong>

<i>, <em>

<u>, <s>

<a href="...">

<code>

<pre><code>...</code></pre>

<blockquote>

❌ Не поддерживаются сложные теги (div, style, span style, таблицы и т.п.)

Типичные ошибки
telegram_error: chat not found

Неверный TG_CHAT_ID

Бот не добавлен в чат

Нет прав писать в группу

telegram_error: can't parse entities

Невалидная HTML-разметка

Незакрытые теги

401 unauthorized

Неверный password

Безопасность

Не логирует токен и пароль

Рекомендуется:

ограничить доступ по IP (Firewall)

хранить conf.env с правами 600

использовать reverse-proxy с HTTPS при доступе извне
