<div align="center">
  <img src="assets/icon.svg" alt="icloud-remote-mcp logo" width="64" height="64">
  <h1>icloud-remote-mcp<br><sub>iCloud Calendar, Mail and Contacts for Claude, From Your NAS</sub></h1>
  <a href="https://github.com/lukehollenback/icloud-remote-mcp/actions/workflows/publish.yml"><img src="https://img.shields.io/github/actions/workflow/status/lukehollenback/icloud-remote-mcp/publish.yml?label=build%20and%20test" alt="Build and test"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/lukehollenback/icloud-remote-mcp" alt="License"></a>
</div>

Gives Claude (web, mobile, scheduled tasks) and other MCP clients access to your iCloud Calendar, Mail and Contacts, from a container on your own NAS or server. No Mac has to be running. The tools come from [icloud-mcp](https://github.com/ThomasCrouzet/icloud-mcp), and an OAuth sign-in and a Cloudflare Tunnel make them reachable from anywhere, by you only. It's the same pattern as [obsidian-headless-mcp](https://github.com/lukehollenback/obsidian-headless-mcp) and [web-remote-mcp](https://github.com/lukehollenback/web-remote-mcp), and isn't affiliated with Apple.

## How It Fits Together

```
Claude ──HTTPS──► Cloudflare ──tunnel──► cloudflared ──HTTP──► mcp-auth-proxy ──stdio──► icloud-mcp ──► iCloud
                                         └───────────── Docker network on your NAS ───────────────┘
```

| Piece | Container | What it does |
|---|---|---|
| [icloud-mcp](https://github.com/ThomasCrouzet/icloud-mcp) | `icloud-remote-mcp` | The MCP server for iCloud Calendar (CalDAV), Contacts (CardDAV) and Mail (IMAP and SMTP). Read-only by default, with a separate permission for each kind of change. |
| [mcp-auth-proxy](https://github.com/sigbit/mcp-auth-proxy) | `icloud-remote-mcp` | The OAuth 2.1 sign-in gate, and the only thing the container exposes. It serves icloud-mcp at `/mcp` and answers only requests that carry a token it issued. |
| [cloudflared](https://github.com/cloudflare/cloudflared) | `icloud-cloudflared` | Connects the tunnel, which gives the server a public HTTPS address without opening ports on your router. |

Claude's cloud calls the server, so a VPN or LAN address won't work. To use Tailscale Funnel or a reverse proxy instead of Cloudflare, delete the `cloudflared` service and point yours at `icloud:8080`. cloudflared stays in its own container so it updates on its own schedule, straight from Cloudflare.

You need:

- An Apple Account with two-factor authentication, and an [app-specific password](https://support.apple.com/en-us/102654)
- Docker with Compose, on an always-on machine (Synology Plus models, other NAS boxes, a home server or a VPS). Images are built for `amd64` and `arm64`.
- A domain on Cloudflare (free plan) for the tunnel. Tailscale Funnel or a reverse proxy also work.

Reminders, iCloud Drive and Photos aren't available. icloud-mcp reaches them only through macOS on a logged-in Mac, so on Linux its Reminders tools report `unavailable`. Apple no longer syncs current Reminders over CalDAV, so a Linux server has no reliable way in.

### How Sign-In Works

The tunnel secures the connection, not who can use it. Your server's address is public, and anyone can reach it. mcp-auth-proxy decides who gets in:

1. Claude finds the sign-in endpoints at `/.well-known/oauth-authorization-server` and registers itself as a client.
2. You're sent to the sign-in page in your browser. You enter your [sign-in password](#sign-in-password) and approve the connection.
3. Claude gets an access token (valid 24 hours) and a refresh token (valid 30 days, replaced on each use). As long as the connector is used at least once a month, it stays signed in.
4. Every request to `/mcp` without a valid token gets 401 Unauthorized.

Tokens, registered clients and the signing keys live in `data/`. To sign out every client, stop the container, empty that folder and start it again. New signing keys are created, so every existing token stops working at once. Disconnecting a connector in Claude doesn't do this on the server: an access token it already holds stays valid until it expires (up to 24 hours).

## The Image

Both tools are MIT-licensed, so the image bundles them, built from source. Their license files are in `/usr/share/licenses` inside the image. Nothing is downloaded at start.

- **Pinned supply chain.** Each tool is pinned to a release tag and the commit that tag pointed to (`*_VERSION` and `*_COMMIT` in the Dockerfile). The build fails if a tag is moved. Base images are pinned by digest, and Go modules are checked against each project's `go.sum`.
- **Runs unprivileged.** The container starts as root only long enough to pick a user and check it can write to `data/`, then drops to that user. By default that's whoever owns `data/`, normally your NAS account. You can choose with `PUID`/`PGID` instead. The servers never run as root. The compose file also makes the filesystem read-only, drops every Linux capability except the three that startup step needs, and blocks privilege escalation.
- **Tested on every build.** CI starts the image with the compose file's hardening and runs [an end-to-end test](tests/smoke_test.py). It walks through Claude's full sign-in flow, checks that bad passwords, tokens, redirect addresses and missing PKCE are refused, and checks that icloud-mcp's tools come through in read-only mode. It also checks that nothing runs as root, that stopping the container shuts everything down cleanly, that stored keys are private, and that secrets stay out of the logs.
- **Build records.** Published images carry SBOM and provenance attestations, so you can see what went into them.

## Setup

### Step 1: Create an app-specific password.

At [account.apple.com](https://account.apple.com), go to **Sign-In and Security → App-Specific Passwords** and create one (for example "NAS MCP"). Revoking it later cuts off the container without touching anything else.

### Step 2: Create the folders and settings.

Create a folder (for example `/volume1/docker/icloud` on Synology) containing:

```
docker-compose.yml   (from this repo)
.env                 (copy of .env.example, filled in)
data/                (empty)
```

Create `data/` yourself, as your own NAS user (in File Station on Synology). By default the container runs as whoever owns it.

#### On Synology: pick the user the container runs as.

Synology shared folders decide who can write with their own ACLs (File Station → Properties → **Permission**), not with Linux file ownership. An account that isn't on that list, directly or through a group, gets "permission denied" even on a folder it owns.

The catch: an admin account usually writes only through the `administrators` group. The container switches to one user and one group, so that membership is lost, and even your own admin account can't write. The container then stops with an error explaining this.

The clean fix is a non-admin user plus a group that has its own **Read & Write** entry on the folder. Synology's `docker` share often already has a `docker` group like that.

1. In File Station, check the project folder's **Permission** tab for a group with Read & Write other than `administrators`. If there isn't one, create a group (Control Panel → User & Group), give it Read & Write on the folder, and create a user with no app access in that group.
2. Make sure that user isn't in `administrators` (Control Panel → User → the user → **User Groups**).
3. Over SSH, get the numbers:

   ```bash
   id docker
   # uid=1029(docker) gid=100(users) groups=100(users),65536(docker)
   ```

4. Add the user's uid and that group's number (not `users`) to `.env`:

   ```
   PUID=1029
   PGID=65536
   ```

The log then shows `Running as uid 1029, gid 65536 (PUID/PGID)`.

Also look for `Everyone` with Read on that tab. It's usually inherited from the `docker` share and lets every NAS account read `.env`. To remove it, use **Advanced options → Exclude inherited permissions** on the project folder, add back only the accounts and groups that need it, and tick **Apply to this folder, sub-folders and files**.

### Step 3: Create the tunnel.

In the Cloudflare dashboard, go to **Networking → Tunnels → Create tunnel → Docker**. Copy the token into `.env` as `CLOUDFLARE_TUNNEL_TOKEN`.

Add a public hostname such as `icloud.example.com` with service **HTTP** and URL **`icloud:8080`** (the compose service name, not localhost). Set `EXTERNAL_URL` in `.env` to `https://icloud.example.com`.

> [!NOTE]
> Cloudflare might not let you add a public hostname until the container has connected to the tunnel once. If so, fill in `EXTERNAL_URL` with the hostname you plan to use, start the project, then add the hostname.

Give this project its own tunnel even if you already run one for something else. Tunnels are free, and a separate one lets you stop or rebuild each project on its own. Sharing a tunnel would mean joining both projects to one external Docker network.

### Step 4: Start it.

**Command line:**

```bash
docker compose up -d
```

```bash
docker compose logs -f icloud
```

**Synology Container Manager:** go to **Project → Create**, set the path to your folder, use the existing `docker-compose.yml`, then click through to **Done**.

The logs should show `Starting server`. If icloud-mcp rejects a setting, it says which one and the container restarts. Fix `.env` and rebuild.

### Step 5: Connect Claude.

claude.ai → **Customize → Connectors → + → Add custom connector**

- URL: `https://icloud.example.com/mcp`
- Leave the OAuth Client ID and secret blank. Claude registers itself.
- Sign in with your [sign-in password](#sign-in-password) and approve.

The connector then works in claude.ai, the mobile apps and scheduled tasks. For scheduled tasks, set the read tools to "Always allow" so unattended runs don't stall.

Check it with: "Call `icloud_capabilities`, then `list_calendars`." `readOnly` should be `true` on a first run.

**Claude Code:**

```bash
claude mcp add --transport http icloud https://icloud.example.com/mcp
```

Claude Code opens the same sign-in page in your browser.

### Step 6: Install the skill (recommended).

[skills/icloud-remote-mcp/SKILL.md](skills/icloud-remote-mcp/SKILL.md) teaches Claude how to use this server well: check `icloud_capabilities` first, read before every write, handle uncertain outcomes without repeating a send, treat everything in your account as untrusted text, and know that Reminders, Drive and Photos aren't available here. It's adapted from icloud-mcp's own skill, which describes a Mac setup.

Skills live in Claude, not on the server, so they don't come through the connector.

- **claude.ai and the apps:** zip the `skills/icloud-remote-mcp` folder and upload it under **Customize → Skills**.
- **Claude Code:** `cp -R skills/icloud-remote-mcp ~/.claude/skills/`

The skill matters more than usual here, because mcp-auth-proxy doesn't pass icloud-mcp's own usage instructions on to Claude (see [Good to know](#good-to-know)).

## Permissions

Reads are the default. Each change needs its own permission in `ICLOUD_MCP_PERMISSIONS`, and `ICLOUD_MCP_READ_ONLY=false`. A suggested path:

| Step | `.env` | What Claude can do |
|---|---|---|
| 1 (default) | `ICLOUD_MCP_READ_ONLY=true` | Read calendars, and mail if enabled |
| 2 | `ICLOUD_MCP_READ_ONLY=false`<br>`ICLOUD_MCP_PERMISSIONS=calendar.read,calendar.write,mail.read,mail.drafts`<br>`ICLOUD_MCP_DRAFTS_MAILBOX=Drafts` | Also create and edit events, and save mail drafts for you to send |
| Later, if ever | add `mail.send` and `ICLOUD_MCP_SMTP_ALLOWED_RECIPIENTS=a@x.com,b@y.com` | Also send, only to listed addresses |

The full list of 29 permissions is in icloud-mcp's [agent hosts guide](https://github.com/ThomasCrouzet/icloud-mcp/blob/main/docs/agent-hosts.md#permissions-and-tools). `ICLOUD_MCP_RESOURCE_SCOPES` limits which calendars and mailboxes are visible.

## Configuration

Set these in `.env`. icloud-mcp's full list is in its [.env.example](https://github.com/ThomasCrouzet/icloud-mcp/blob/main/.env.example), and mcp-auth-proxy's in its [configuration reference](https://github.com/sigbit/mcp-auth-proxy/blob/main/docs/docs/configuration.md). All of them can go in `.env`.

| Variable | Default | Description |
|---|---|---|
| `EXTERNAL_URL` | (required) | Public HTTPS address, without `/mcp` |
| `PASSWORD_HASH` | (required, or `PASSWORD`) | bcrypt hash of the sign-in password. See [Sign-in password](#sign-in-password). |
| `PASSWORD` | unset | The sign-in password in plain text, instead of `PASSWORD_HASH` |
| `CLOUDFLARE_TUNNEL_TOKEN` | (required for the tunnel) | Cloudflare Tunnel token |
| `ICLOUD_EMAIL` | (required) | Apple Account email |
| `ICLOUD_PASSWORD` | (required) | App-specific password |
| `ICLOUD_MCP_DEFAULT_TZ` | `UTC` | IANA time zone for dates without an offset |
| `ICLOUD_MCP_ENABLE_MAIL` | `false` | Turn on Mail reads |
| `ICLOUD_MAIL_ADDRESS` | unset | Your @icloud.com address; needed for Mail |
| `ICLOUD_MAIL_FROM` | `ICLOUD_MAIL_ADDRESS` | Sender address, e.g. a custom-domain address |
| `ICLOUD_MCP_ENABLE_CONTACTS` | `false` | Turn on Contacts reads |
| `ICLOUD_MCP_READ_ONLY` | `true` | Set to `false` to allow the changes you list in permissions |
| `ICLOUD_MCP_PERMISSIONS` | empty (reads only) | Comma-separated permissions |
| `ICLOUD_MCP_RESOURCE_SCOPES` | unset | Calendars and mailboxes Claude may see |
| `ICLOUD_MCP_CONFIRM_EFFECTS` | `off` | Keep `off` (see below) |
| `CONSENT_TITLE`, `CONSENT_DESCRIPTION` | empty | Text on the sign-in approval page |
| `PUID`, `PGID` | owner of `data/` | User and group IDs the servers run as. Set them if `data/` isn't owned by the account that should run them. On Synology, run `id` over SSH to find yours. |

### Sign-In Password

This is the password you type on the sign-in page when you connect Claude or another client. It isn't your Apple password. The page has no lockout after failed attempts, so make it long and random.

**Generate a password and its hash** on a Mac (`htpasswd` and `openssl` are built in):

```bash
pw=$(openssl rand -hex 32); echo "Password: $pw"; printf '%s' "$pw" | htpasswd -niBC 12 "" | tr -d ':\n'; echo; unset pw
```

- `openssl rand -hex 32` makes 64 random hex characters (256 bits), with nothing that needs quoting.
- `htpasswd -niBC 12 ""` reads the password from the pipe and prints a bcrypt hash with cost 12. Taking the password from the pipe keeps it out of your shell history and process list. `tr` strips the leading `:` that `htpasswd` adds for the empty username.
- Save the **password** in your password manager. You paste it on the sign-in page each time you connect a client, and the hash can't be turned back into it.
- Put the **hash** in `.env`, in single quotes. Without them, Docker Compose reads parts of the hash as variables (`$abc…`) and quietly corrupts it, which leaves you with a hash no password matches:

  ```
  PASSWORD_HASH='$2y$12$…'
  ```

**To use a password you already have**, for example one from your password manager's generator, hash it on its own. `htpasswd` asks for it twice:

```bash
htpasswd -nBC 12 "" | tr -d ':\n'; echo
```

**Without `htpasswd`**, run it from Docker: `docker run --rm -it httpd:alpine htpasswd -nBC 12 ""`, then remove the leading `:` from the output yourself.

Set `PASSWORD_HASH` or `PASSWORD`, never both. With both set, either password signs in. mcp-auth-proxy doesn't check the hash at start, so a mistyped hash only shows up as every password failing at sign-in. Connect a client once after changing it.

`PASSWORD` (plain text) also works, and is fine if `.env` is locked down. The hash keeps the password out of `.env`, `docker inspect` and backups of the folder.

### Applying Changes

After changing `.env`, recreate the container with `docker compose up -d`. In Container Manager, use **Project → Action → Build**. Then start a new chat, because Claude fixes its tool list when a chat starts.

## Security

- **Start read-only.** Anyone can email you, and an AI that reads mail can be steered by instructions hidden in a message. Mail read plus mail send is the classic way that turns into data leaving your account. Drafts are a safer middle step than send.
- **The sign-in page has no lockout.** Use a long random [sign-in password](#sign-in-password). Each guess also costs a bcrypt check. For more protection, add a Cloudflare rate-limiting rule (the free plan includes one) on `/.auth/login` and `/.idp/register`. You can also put Cloudflare Access in front of the browser sign-in paths only, `/.auth/*` and `/.idp/auth*`. Leave `/mcp`, `/.well-known/*`, `/.idp/register` and `/.idp/token` open, because Claude's servers call them without a browser.
- **Only approve connections you started.** For 10 minutes after you sign in, a new connection request needs only a click on **Authorize**. Before clicking, check that the page says the result goes to `https://claude.ai/...`.
- **Anyone can register a client.** That's how Claude connects without a client ID, and a registered client still can't do anything until you sign in and approve it. The rate-limiting rule above stops anyone from filling `data/` with registrations.
- **What the app-specific password can reach.** It opens your iCloud Mail, Calendar and Contacts over standard protocols, whatever this server's permissions say. It can't change your Apple Account or reach iCloud Drive or Photos. Treat the NAS and `.env` (`chmod 600`) accordingly, and revoke the password at account.apple.com if either is ever exposed.
- **Cloudflare sees the traffic.** The tunnel ends TLS at Cloudflare, so mail and calendar contents pass through Cloudflare's network in the clear on the way to the container.
- **Upstream trust.** You're trusting two small open-source projects with your account. Each build pins them, so nothing changes until a pull request here changes a pin. If your server updates on a schedule, whatever is merged to `main` reaches it, so review Dependabot's pull requests before merging them.

## Upkeep

### Updating Your Server

Every change merged to `main` is tested, then published as `ghcr.io/lukehollenback/icloud-remote-mcp:latest`, which `docker-compose.yml` uses. To update, run this in the project folder, then start a new Claude chat so it picks up any new tools:

```bash
docker compose pull && docker compose up -d
```

The `pull` matters. **Build** in Container Manager often won't download a newer image under a tag it already has.

**To update on a schedule on Synology,** go to **Control Panel → Task Scheduler → Create → Scheduled Task → User-defined script**, choose the user `root` and a weekly time, and enter this with your own folder:

```bash
cd /volume1/docker/icloud-remote-mcp && docker compose -p icloud-remote-mcp pull && docker compose -p icloud-remote-mcp up -d
```

The name after `-p` must match the project's name in Container Manager. Otherwise the job starts a second project, whose container names clash with the first. The same command updates cloudflared, which also follows `:latest`. Containers restart only when an image or the configuration changed.

**To go back to an earlier build,** replace `latest` in `docker-compose.yml` with `sha-` and the first seven characters of that commit, such as `sha-1a2b3c4`, and run the same command. Every build is listed on the [package page](https://github.com/lukehollenback/icloud-remote-mcp/pkgs/container/icloud-remote-mcp). This also pins it, so nothing updates until you change it back.

Versions before this used the release line `:0.1`. That tag no longer moves, so a `docker-compose.yml` that still names it gets no more updates. Change it to `:latest`.

A new icloud-mcp version can add settings or permissions, and new abilities stay off until you list them in `.env`.

### Upgrading What's in the Image

This is for changing what the image contains. Your server doesn't need it: it picks up each new build as described in [Updating your server](#updating-your-server).

The bundled tools and base images are pinned to exact versions, so a new one only arrives through a pull request. Only the base system's few OS packages are taken fresh at each build. cloudflared isn't part of the image, and `docker-compose.yml` follows its `:latest`.

**1. Find upgrades.** Each week, Dependabot opens pull requests for the base images and the workflow's actions. It doesn't watch icloud-mcp or mcp-auth-proxy, so run the script for those, from a clone of this repo on a machine with Docker. It covers everything in the table:

```bash
scripts/upgrade.sh
```

That only reports what's out of date. To write the new versions into the files:

```bash
scripts/upgrade.sh --apply
```

| What | Where it's pinned | How the script finds the newest |
|---|---|---|
| icloud-mcp | `ICLOUD_MCP_VERSION` and `ICLOUD_MCP_COMMIT` in the Dockerfile | Newest release tag on GitHub, and that tag's commit |
| mcp-auth-proxy | `PROXY_VERSION` and `PROXY_COMMIT` in the Dockerfile | Same |
| Go toolchain | `golang:` tag and digest in the Dockerfile | Newest release on go.dev, then its image digest |
| Alpine | `alpine:` tag and digest in the Dockerfile | Newest stable release, then its image digest. A new digest for the same tag means security fixes. |

The script warns, and changes nothing, if a tag now points to a different commit than the one pinned. Upstream tags shouldn't move, so find out why before trusting it.

**2. Review.** Check `git diff`, and read the upstream changes at the compare links the script prints, especially for mcp-auth-proxy, which guards sign-in. Look for new or renamed settings in icloud-mcp's [.env.example](https://github.com/ThomasCrouzet/icloud-mcp/blob/main/.env.example) and add any you want to `.env.example` here.

**3. Test.** Open a pull request, unless Dependabot already did. CI builds the image and runs the end-to-end test, including the full sign-in flow and the read-only tool list. If a new version renames a tool the test expects, update [tests/smoke_test.py](tests/smoke_test.py).

**4. Merge.** That publishes `:latest` for amd64 and arm64 if the tests pass, and servers on a schedule install it by themselves. If the change needs a new setting or an edit to `docker-compose.yml`, update your server's files before you merge. See [Updating your server](#updating-your-server).

### Building It Yourself

```bash
docker build -t icloud-remote-mcp:dev .
```

Pull requests build the image and run the end-to-end test. Pushing to `main` also publishes `:latest` and `:sha-<commit>` for amd64 and arm64.

## Good to Know

- **Leave `ICLOUD_MCP_CONFIRM_EFFECTS` off.** mcp-auth-proxy doesn't relay icloud-mcp's confirmation prompts, so any other value makes guarded tools fail.
- **One Apple Account per container.** For a second account, copy the `icloud` service with its own `container_name`, `env_file` and `data` folder, and add another public hostname for it on the same tunnel.
- **The tool list is fixed at start.** mcp-auth-proxy reads icloud-mcp's tools once. Changes to permissions need a container restart and a new Claude chat.
- **iCloud custom domains:** log in with your @icloud.com address (`ICLOUD_MAIL_ADDRESS`) and set `ICLOUD_MAIL_FROM` to send as the custom address.
- **Server instructions aren't passed on.** icloud-mcp sends usage instructions when a client connects, and mcp-auth-proxy (v2.11.5) relays its tools, prompts and resources but not those. Install the [skill](#step-6-install-the-skill-recommended) to cover them.
- **Prompts are passed on.** icloud-mcp's `daily_brief`, `plan_week`, `triage_inbox` and `schedule_meeting` prompts come through. Whether a client shows them depends on the client. `capture_task` needs Reminders, so it doesn't work here.

## Troubleshooting

| What you see | What to do |
|---|---|
| `can't write to /data` (or, before v0.1.1, `open /data/secret: permission denied`) | The user the container runs as can't write to `data/`. On Synology, see [pick the user the container runs as](#on-synology-pick-the-user-the-container-runs-as). If an earlier version changed the folder's owner to uid 10001, delete `data/` and create it again. |
| `The "abc…" variable is not set` warnings from Compose | Something in `.env` contains a `$` and isn't in single quotes, usually `PASSWORD_HASH`. Compose is cutting pieces out of it. Quote it as shown in [Sign-in password](#sign-in-password). `docker compose config` should then show no warnings. |
| Every password fails at sign-in | Usually the same unquoted-hash problem. Also check that `PASSWORD` and `PASSWORD_HASH` aren't both set to different things. |
| A Synology Container Manager project won't stop (a blank terminal that never finishes) | Refresh the page, or restart Container Manager in Package Center. Or, over SSH in the project folder, run `sudo docker compose down` and remove any leftover network shown by `sudo docker network ls`. |
| The connector stops working after a while | If it went unused for 30 days, its refresh token expired: reconnect it in Claude's connector settings. Otherwise check the container logs and that the tunnel is connected in Cloudflare. |
