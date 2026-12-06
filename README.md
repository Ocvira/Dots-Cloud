![Dots Cloud by Ocvira AI](docs/images/dots-banner.png)

# Dots Cloud

Dots Cloud connects your Dot to Telegram, Slack, Yandex Disk and Twitch through MCP. It runs as a single process on your
Linux server with a web panel for setup, status and logs.

## Install

Use Linux x64 with Bash, GNU coreutils, Node.js 24.5 or later, npm, tar, unzip and `flock`. Install `curl` if you want
the setup script to download the release from GitHub. Set the site's DocumentRoot to its `public/` subdirectory.

Save [dots-cloud.sh](https://github.com/Ocvira/Dots-Cloud/releases/latest/download/dots-cloud.sh) in the site directory
next to `public/` and run it under an ordinary user account.

```sh
sh dots-cloud.sh
```

The menu shows the selected site and account, the installed version, the local release and the service state.
Use the arrow keys and Enter, or choose by number in a basic terminal. Esc goes back.

1. Choose **Download release** to prepare the latest release from GitHub in `release/` next to the script. You can also
   unpack the [release archive](https://github.com/Ocvira/Dots-Cloud/releases/latest/download/dots-cloud.tar.gz) into
   `release/` or upload your own complete release there. The menu detects a local release on startup. Downloading asks
   for confirmation before replacing any existing release files.
2. Choose **Install**. The default site directory contains the script and the default account is the current user.
   **Change site or user** is part of the install screen. The selected user must own the site directory and be able
   to read the script and release.
3. Check the site, database action and disk space, then select **Install**. For an existing installation, stop Cloud
   and choose whether to keep the database or create a fresh one. A clean installation prints a new setup code and
   moves the previous application and data to the private backup directory shown in the plan.

```text
site-directory/
  dots-cloud.sh    download, install, update and manage Cloud
  release/         local release files for installing or updating
  public/          web server DocumentRoot, index.html and assets/
  app/             server code, private panel files in web/, dependencies and runtime
  data/
    cloud.sqlite   settings and state
    logs/          Cloud logs
```

The installer shows free disk space. When the release includes size measurements, it also shows the space needed for
preparation and the installed size with dependencies. The release manifest must include the SHA-256 of Linux x64 FFmpeg.

After installation, run the service menu from an administrator terminal. Use a trusted copy of the script that is
readable by the site owner.

```sh
sh dots-cloud.sh service
```

Pass the site directory after `service` when the script is stored elsewhere. Choose **Create service and start Cloud**
to register and enable autostart. The service runs as the site owner. For a hosting process manager, use **Show hosting
startup command**.

Point the HTTPS site's reverse proxy at `127.0.0.1:3291`. Cloud serves the panel and handles its sign-in.

1. Open `/panel` on your HTTPS site.
2. Enter the setup code printed by the installer, the owner's email and your Google OAuth client ID and secret. Copy the
   redirect URI shown by the panel into your Google OAuth application.
3. Sign in with Google using the owner's account. Cloud saves the site address and consumes the setup code.
4. Open **Settings** to connect your accounts and choose which Telegram chats to forward to Slack.
   Set the Twitch playback client ID to enable stream viewing. The default MCP address is `http://127.0.0.1:3292/mcp`.

Keep the database and configuration exports private because they contain credentials.

## Update

Prepare the new release in `release/` and select the installed site directory and account. Stop Cloud through the
administrator service menu or your hosting process manager. Choose **Update** and check both versions.

The updater prepares the release before replacing `app/` and keeps your database, logs, public site and personal
homepage. Start Cloud again from the administrator service menu or your hosting process manager.

## Remove or recover

Stop Cloud and disable its autostart through the current service manager. Run `sh dots-cloud.sh remove` and
review the plan for the installed site directory. The site in `public/`, database, logs and personal homepage are kept.

For an interrupted installation, update or removal, choose **Recover** for the same site directory, or run
`sh dots-cloud.sh recover`. For an interrupted release download, choose **Download release** to recover the
files in `.dots-cloud-download/`. Removal, installation recovery and autostart setup are available without a release
archive.

## Publish a release

Attach `dots-cloud.sh` and `dots-cloud.tar.gz` to the same GitHub release. The archive contains the committed release
files at its root. Record measured disk sizes as `installSize.installedBytes` and `installSize.requiredBytes` in
`runtime/manifest.json` to show them before installation.

```sh
git archive --format=tar.gz --output=dots-cloud.tar.gz HEAD -- \
  install-runtime.mjs LICENSE README.md en.json package.json package-lock.json \
  src public runtime/manifest.json
```

## Manage Cloud

**Manage Cloud** is available for an installed site even without `release/`. Use it to view status, restart the Telegram
listener or tunnel, or stop Twitch viewing. The administrator service menu handles systemd setup, start and stop.
Cloud commands are also available from the CLI as the site user.

```sh
CLOUD_DB="$PWD/data/cloud.sqlite"
node app/src/main.cjs status "$CLOUD_DB"
node app/src/main.cjs restart:telegram:listener "$CLOUD_DB"
node app/src/main.cjs restart:tunnel "$CLOUD_DB"
node app/src/main.cjs stop:stream "$CLOUD_DB"
```

Before the first sign-in, `node app/src/main.cjs setup-code "$CLOUD_DB"` prints the setup code again.
Start Twitch viewing from the panel or with `stream_start` in MCP.

## Home page

Edit `public/index.html` for the home page and keep its public resources in `public/assets/`. The installer fills in
missing public files. When updating a site that has a legacy home page in `app/content/home/`, Cloud uses its
`index.html` to fill an empty web root and can still serve missing assets from the legacy directory.

## Project status

Dots Cloud is an independent project in active development. OpenAI Codex wrote the implementation under the maintainer’s
direction. We’ll keep improving it. The software is provided as is, without warranty, under the [MIT License](LICENSE).
