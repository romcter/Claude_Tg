"""Single configuration point: every path the bot uses. Defaults equal the previous hard-coded values;
each can be overridden by an environment variable (CCTB_*)."""
import fcntl, os, shutil

HOME = os.path.expanduser("~")


def _p(env, default):
    return os.path.expanduser(os.environ.get(env) or default)


CLAUDE_HOME = _p("CCTB_CLAUDE_HOME", os.path.join(HOME, ".claude"))
APP_HOME = _p("CCTB_HOME", os.path.join(HOME, "Library", "Application Support", "Claude_Tg"))
_ENV_NEW = os.path.join(APP_HOME, "telegram.env")
_ENV_LEGACY = os.path.join(CLAUDE_HOME, "telegram.env")
# secrets: token + chat id. Lives in Application Support; an older install keeps working from ~/.claude until moved.
ENV_FILE = _p("CCTB_ENV_FILE", _ENV_LEGACY if (os.path.exists(_ENV_LEGACY) and not os.path.lexists(_ENV_NEW)) else _ENV_NEW)
LEGACY_STATE_DIR = os.path.join(CLAUDE_HOME, ".tg-state")
STATE_DIR = _p("CCTB_STATE_DIR", os.path.join(APP_HOME, "state"))
PID_FILE = _p("CCTB_PID_FILE", os.path.join(APP_HOME, "bot.pid"))
LOG_FILE = _p("CCTB_LOG_FILE", os.path.join(APP_HOME, "bot.log"))
BOT_DIR = _p("CCTB_BOT_DIR", os.path.dirname(os.path.abspath(__file__)))  # the bot runs from where its code is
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
    a bot still running from the old location keeps working. The copy goes to a temp dir under a lock and is
    renamed into place, so other processes never see a half-filled STATE_DIR; after a failure it is retried."""
    if os.path.isdir(STATE_DIR) or not os.path.isdir(LEGACY_STATE_DIR):
        return
    tmp = STATE_DIR + ".migrating"
    try:
        os.makedirs(os.path.dirname(STATE_DIR), exist_ok=True)
        with open(STATE_DIR + ".lock", "w") as lf:
            fcntl.flock(lf, fcntl.LOCK_EX)
            if os.path.isdir(STATE_DIR):
                return
            shutil.rmtree(tmp, ignore_errors=True)
            try:
                shutil.copytree(LEGACY_STATE_DIR, tmp)
                os.rename(tmp, STATE_DIR)
            finally:
                shutil.rmtree(tmp, ignore_errors=True)
    except OSError:
        pass


_migrate_state()
