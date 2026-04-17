PowerShell watcher for a District event page that waits for the text Book Tickets, clicks that button when it appears, and sends ntfy notifications.

Files
watch-district-boolean.ps1 - main watcher
district.config.json - default config source for eventUrl and ntfy
district.config.example.json - optional template if sharing without real credentials
What It Does
Before match:

Opens a fresh Edge tab for the target URL.
Waits 30 seconds.
Reads the rendered page text through Edge DevTools.
If Book Tickets is not present, prints False, closes the tab, and waits until the next cycle.
Repeats every 60 seconds.
On first match:

Prints True.
Clicks the Book Tickets button in the open tab.
Keeps that tab open.
Stops all further checking.
Sends ntfy notifications every 60 seconds, up to 10 total.
Requirements
Windows
Microsoft Edge installed
PowerShell
curl.exe available in PATH
Default Values
In watch-district-boolean.ps1:

MatchText = "Book Tickets"
PollIntervalSeconds = 60
CheckWindowSeconds = 30
NotificationIntervalSeconds = 60
MaxNotifications = 10
ConfigPath = ".\district.config.json"
Config
The script reads these values from district.config.json unless overridden by command-line parameters:

eventUrl
ntfy.server
ntfy.topic
ntfy.token
Minimal example:

{
  "eventUrl": "https://www.district.in/events/your-event",
  "ntfy": {
    "server": "https://ntfy.sh",
    "topic": "your-topic",
    "token": ""
  }
}
Run
Run with config:

powershell -ExecutionPolicy Bypass -File .\watch-district-boolean.ps1
Run once:

powershell -ExecutionPolicy Bypass -File .\watch-district-boolean.ps1 -RunOnce
Override the URL directly:

powershell -ExecutionPolicy Bypass -File .\watch-district-boolean.ps1 -Url "https://www.district.in/events/your-event"
Override ntfy directly:

powershell -ExecutionPolicy Bypass -File .\watch-district-boolean.ps1 `
  -NtfyServer "https://ntfy.sh" `
  -NtfyTopic "your-topic" `
  -NtfyToken ""

Notes
The script uses a dedicated Edge profile directory: .\.edge-district-boolean-profile
The script checks rendered page text, not raw HTML.
The tab is only kept open after a successful match.
If the page structure changes, the button-click selector may need adjustment.
