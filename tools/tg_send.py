"""Send one file to the bot's allowed user via Telegram sendDocument.
Runs INSIDE the secondbrain-bot container so the token never leaves it.
Prints only the HTTP status and Telegram's ok/description (never the token).
Usage: python tg_send.py <file> <caption>"""
import os
import sys

import httpx

path, caption = sys.argv[1], sys.argv[2]
token = os.environ["TELEGRAM_BOT_TOKEN"]
chat = os.environ["TELEGRAM_ALLOWED_USER_ID"]
with open(path, "rb") as f:
    r = httpx.post(
        f"https://api.telegram.org/bot{token}/sendDocument",
        data={"chat_id": chat, "caption": caption},
        files={"document": (os.path.basename(path), f, "application/vnd.android.package-archive")},
        timeout=180,
    )
body = r.json()
print(r.status_code, body.get("ok"), body.get("description", ""))
