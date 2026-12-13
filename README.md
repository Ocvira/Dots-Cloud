![Dots Cloud by Ocvira AI](docs/images/dots-banner.png)

# Dots Cloud

This branch contains the **1.1 development build**. It runs a local MCP server with one tool, `get_status`,
which returns the Cloud version and start time. You can install and manage this build from a terminal.

## Install on Linux

Choose a private directory outside the web root. Its owner must be the non-root account that will run Cloud.
Each directory is a separate installation. The script always manages the directory it lives in.

You need Bash, GNU coreutils, Node.js 24.5 or later and npm. Allow about 100 MiB of free space for this build,
including temporary files. An administrator also needs `runuser` to run installation tasks as the directory owner.

1. Put [dots-cloud.sh](dots-cloud.sh) in the installation directory.
2. For this development build, put `package.json`, `en.json`, `LICENSE` and `src/` from the same revision
   in `release/` beside the script.
3. Open a terminal in the installation directory and run the menu.

```sh
sh dots-cloud.sh
```

Use the arrow keys and Enter to select an action. Esc cancels a menu. Basic terminals show numbered choices.

1. Choose **Install Dots Cloud**. Check the requirements, directory and account.
2. Press Enter to accept the proposed MCP port or enter a free port from 1024 through 65535.
3. Review the paths and disk space. **Change settings** returns to the port prompt. **Install** writes the files.
4. On a systemd host, an administrator can choose **Create and start service** or **Later**.

The installer prepares the application in a temporary directory, runs npm with lifecycle scripts disabled
and moves the result to `app/`. npm generates a local lockfile. If installation stops early, reopen the menu.
Choose **Install Dots Cloud** to retry or **Finish setup** if the application is already in place without settings.

```text
installation/
  dots-cloud.sh      menu for this directory
  release/           installation source
  app/               application, node_modules and package-lock.json
  data/
    config.json      MCP port
    logs/            daily JSONL logs in UTC
```

### Download a release

Once a 1.1 archive is published, you can start with just the script. **Download release** uses curl, GNU tar
and gzip to fetch `dots-cloud.tar.gz` from the
latest [GitHub release](https://github.com/Ocvira/Dots-Cloud/releases/latest).
This action stays available after a manual upload or installation. Replacing `release/` discards local edits
in that folder and requires confirmation. The installed `app/` and `data/` stay intact.

## Manage Cloud

Choose **Run in terminal** to keep Cloud in the foreground. Stop it with Ctrl+C. Connect your local MCP client
to the address shown in the menu. Keep this endpoint private. It listens on `127.0.0.1` and has no authentication.

Reopen `sh dots-cloud.sh` in the same directory to manage the installation.

- **Status** shows the local listener, systemd state and autostart separately. The menu checks the response
  to `HEAD /mcp` and matches the reported process to `app/` using Linux `/proc`. Call `get_status` from an MCP
  client to verify a tool call. Neither operation needs a database.
- **Logs** shows the last 30 entries in the latest daily log.
- **Settings** changes the port while Cloud is stopped. A copied directory keeps the original port.
  To run both copies at once, open the copy's menu and select another port. Stopped installations do not
  reserve ports.

### Start automatically with systemd

An administrator can choose **Create and start service** at the end of setup or later in the same menu.
Only run a trusted script as root. Review the unit path, account, working directory and command before confirming.
The service runs Cloud as the directory owner. **Start**, **Stop** and **Restart** control the service. **Service** lets
you enable or disable autostart without changing the current run.

The folders `dots-cloud` and `dots-cloud-girl` produce `dots-cloud.service` and `dots-cloud-girl.service`.
Other folder names receive a `dots-cloud-` prefix. Choose different folder names for separate services.
If the unit file, working directory or account differs, the menu refuses to manage that service.

## Run from source

With production dependencies installed, run these commands from the application directory as its owner.
Choose an available port. Use `init` only once, when there is no configuration.

```sh
npm run cloud -- init 3292
npm start
```

The example gives you `http://127.0.0.1:3292/mcp`. In a checkout, Cloud keeps `data/` in the project root.
In an installed `app/` directory, it uses the adjacent `data/`. To change an existing port while Cloud is
stopped, run `npm run cloud -- set-port 3293`.

This build supports fresh installs. Update, removal and settings transfer from the earlier prototype are pending.

## Project status

Dots Cloud is an independent project in active development. OpenAI Codex wrote the implementation under the maintainer’s
direction. We’ll keep improving it. The software is provided as is, without warranty, under the [MIT License](LICENSE).
