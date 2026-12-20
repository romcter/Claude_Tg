"""Single configuration point: every path the bot uses. Defaults equal the previous hard-coded values;
each can be overridden by an environment variable (CCTB_*)."""
import os, shutil

HOME = os.path.expanduser("~")


def _p(env, default):
    return os.path.expanduser(os.environ.get(env) or default)


CLAUDE_HOME = _p("CCTB_CLAUDE_HOME", os.path.join(HOME, ".claude"))
APP_HOME = _p("CCTB_HOME", os.path.join(HOME, "Library", "Application Support", "Claude Telegram"))
ENV_FILE = _p("CCTB_ENV_FILE", os.path.join(CLAUDE_HOME, "telegram.env"))  # secrets: token + chat id
LEGACY_STATE_DIR = os.path.join(CLAUDE_HOME, ".tg-state")
STATE_DIR = _p("CCTB_STATE_DIR", os.path.join(APP_HOME, "state"))
PID_FILE = _p("CCTB_PID_FILE", os.path.join(APP_HOME, "bot.pid"))
LOG_FILE = _p("CCTB_LOG_FILE", os.path.join(APP_HOME, "bot.log"))
BOT_DIR = _p("CCTB_BOT_DIR", os.path.join(CLAUDE_HOME, "telegram-bot"))
HOOKS_SETTINGS = _p("CCTB_HOOKS_SETTINGS", os.path.join(BOT_DIR, "hooks.settings.json"))
PROJECTS_ROOT = os.path.realpath(_p("CCTB_PROJECTS_ROOT", os.path.join(HOME, "Documents", "my_app")))


def _find(name, env, extra):
    if os.environ.get(env):
        return os.environ[env]
    found = shutil.which(name)
    if found:
        return found
    for c in extra:
        if os.access(c, os.X_OK):
            return c
    return name  # let the caller fail with a clear "not found"


TMUX = _find("tmux", "CCTB_TMUX", ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"])


def _migrate_state():
    """One-time copy of the old state dir (~/.claude/.tg-state) into the new one. Copies, never moves:
    a bot still running from the old location keeps working."""
    try:
        if not os.path.isdir(STATE_DIR) and os.path.isdir(LEGACY_STATE_DIR):
            shutil.copytree(LEGACY_STATE_DIR, STATE_DIR)
    except OSError:
        pass


_migrate_state()
