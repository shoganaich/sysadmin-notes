# Telegram Notifications for Checkmk

Send Checkmk host and service alerts to a Telegram chat, group, or forum topic using [notifications/telegram](notifications/telegram).

The script uses only Python's standard library (no extra packages needed inside the container), escapes special characters safely with HTML formatting, trims long outputs to fit Telegram's 4096-character limit, and can add a clickable **Open in Checkmk** link to every alert.

> **Note:** Finish your first Checkmk startup (`docker compose up -d`) **before** uncommenting the Telegram volume mount in `compose.yaml`. Mounting a file inside `/omd/sites/<site>/...` on an empty volume can cause Docker to pre-create the site folder as `root` and interfere with initial site creation.

---

## 1. Create a Telegram bot and get your Chat ID

1. Open Telegram, message **@BotFather**, and send `/newbot`.
2. Follow the prompts and copy the **Bot Token** (looks like `123456789:ABCdef...`).
3. Start a chat with your new bot and click **Start** (or send `/start`).
   - **If you're using a Telegram group:** add the bot to the group and send `/start` (or mention `@your_bot_username`). Telegram's default *Group Privacy* mode hides normal messages from bots, so `/start` makes sure the group shows up.
4. Run this command to fetch your Chat ID (replace `<BOT_TOKEN>`):

```bash
curl -s "https://api.telegram.org/bot<BOT_TOKEN>/getUpdates" | python3 -m json.tool
```

Look for `"chat": { "id": ... }` and copy that number. Group IDs usually start with `-` or `-100`.

- **Using a Telegram Forum Topic?** Append the topic ID with a colon: `-1001234567890:42`.
- **Got `"result": []`?** Send `/start` to the bot (or in the group) and run the `curl` command again.

---

## 2. Mount the script in Docker Compose

Make sure the script is executable on the host:

```bash
chmod +x notifications/telegram
```

Uncomment the volume mount in [compose.yaml](compose.yaml):

```yaml
    volumes:
      - monitoring:/omd/sites
      - ./notifications/telegram:/omd/sites/${CMK_SITE_ID:-cmk}/local/share/check_mk/notifications/telegram:ro
```

You can store your bot token and chat ID in **either** of two places:

- **Option A (inside Checkmk's UI):** easiest if you want to route different rules to different chats. Leave the Telegram lines commented in `compose.yaml` and enter them in Step 4.
- **Option B (inside `.env`):** keeps secrets out of Checkmk's UI. Uncomment `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, and `CMK_BASE_URL` in both `compose.yaml` and `.env`.

Apply the changes:

```bash
docker compose up -d
```

If you aren't sure what your site ID is (for example if you changed `CMK_SITE_ID` in `.env`), check it with:

```bash
docker compose exec checkmk omd sites
```

Verify Checkmk sees the executable script (replace `cmk` if your site ID is different):

```bash
docker compose exec -u cmk checkmk ls -la /omd/sites/cmk/local/share/check_mk/notifications/
```

---

## 3. Test from the terminal

Send a fake service alert directly through the script before touching the web UI.

If your credentials are in `.env`:

```bash
docker compose exec -u cmk \
  -e NOTIFY_WHAT="SERVICE" \
  -e NOTIFY_NOTIFICATIONTYPE="PROBLEM" \
  -e NOTIFY_HOSTNAME="web-01" \
  -e NOTIFY_HOSTADDRESS="10.0.0.10" \
  -e NOTIFY_SERVICEDESC="Filesystem /" \
  -e NOTIFY_LASTSERVICESTATE="OK" \
  -e NOTIFY_SERVICESTATE="CRITICAL" \
  -e NOTIFY_SERVICEOUTPUT="95% used (19.0 of 20.0 GB)" \
  -e NOTIFY_SHORTDATETIME="2027-01-02 18:00:00" \
  checkmk /omd/sites/cmk/local/share/check_mk/notifications/telegram
```

If you are passing them via UI parameters instead of `.env`, add these lines right before `checkmk`:

```bash
  -e NOTIFY_PARAMETER_1="123456789:replace-with-your-bot-token" \
  -e NOTIFY_PARAMETER_2="123456789" \
  -e NOTIFY_PARAMETER_3="https://checkmk.example.com" \
```

You should receive a formatted alert in Telegram right away.

---

## 4. Configure the Notification Rule in Checkmk 2.5

1. Hard-refresh the Checkmk web UI (`Ctrl+Shift+R`).
2. Go to **Setup → Events → Notifications → Add rule**.
3. Under **Notification method (plug-in)**:
   - Select **Telegram Bot Notification** from the dropdown.
   - Next to **Select parameters**, click **+ Create**.
   - Give the parameter set a description (for example `Telegram Alerts`).
   - Under **Call with the following parameters**, enter up to three values (a new box appears automatically as you type into the previous one):

| Box | Value | Required |
|---|---|---|
| 1 | Bot Token | Yes (unless set in `.env`) |
| 2 | Chat ID (or `chat_id:topic_id`) | Yes (unless set in `.env`) |
| 3 | Checkmk base URL (e.g. `https://checkmk.example.com`) | Optional (adds **Open in Checkmk** link) |

   - Click **Save**.
4. Click **Next step: Recipient**:
   - Change **All contacts of the affected object** to **Explicit users** and pick **one** user (for example `cmkadmin`).
   - Picking one user prevents duplicate Telegram messages if you add more Checkmk users later, and ensures alerts still fire on hosts without a contact group.
5. Click **Next step: Sending conditions** (adjust filters if needed, or keep defaults), then **Next step: General properties**, give the rule a description, and click **Save**.

Notification rules take effect immediately (no *Activate changes* step is needed).

---

## 5. Send a real test from the Checkmk UI

In Checkmk 2.5, **Setup → Events → Notifications → Test notifications** runs in **dry-run (simulation) mode** by default. It tells you *"1 notification would have been sent"* without actually calling Telegram.

To send a real test message from that page:

1. Pick a host or service and a status change (for example `UP` → `DOWN`).
2. Check **Trigger notification for a specific method** (right above the green **Test notifications** button).
3. Select **Telegram Bot Notification** and your parameter set.
4. Click **Test notifications**.

You can also trigger a real notification from **Monitor → All hosts** → click a host → **Commands → Fake check results** (or **Custom notification**).

---

## 6. Troubleshooting

Check Checkmk's notification log (replace `cmk` with your site ID):

```bash
docker compose exec checkmk tail -n 50 /omd/sites/cmk/var/log/notify.log
```

Common issues:

- **Script doesn't appear in the dropdown:** confirm the file is mounted at `/omd/sites/<site>/local/share/check_mk/notifications/telegram`, has `chmod +x`, and still has `# Telegram Bot Notification` on **line 2**. Hard-refresh the browser (`Ctrl+Shift+R`).
- **`unable to find user cmk`:** your `CMK_SITE_ID` in `.env` isn't `cmk`. Run `docker compose exec checkmk omd sites` and use that site name.
- **No such container:** use `docker compose exec checkmk ...` (the service name) instead of hardcoding `docker exec monitoring ...`.
- **Exit codes in `notify.log`:**

| Exit code | Meaning |
|---|---|
| `0` | Delivered to Telegram |
| `1` | Temporary failure (network timeout, Telegram HTTP 429 or 5xx): eligible for retry |
| `2` | Permanent failure (missing/bad token or chat ID, HTTP 4xx): check the Telegram error printed right above it in `notify.log` |

> **Careful:** Never commit `.env` or real bot tokens to Git. If a token is ever exposed in logs or screenshots, rotate it in **@BotFather** (`/mybots` → pick bot → **API Token** → **Revoke current token**).
