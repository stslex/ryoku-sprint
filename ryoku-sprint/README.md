# Sprint

Click the checklist for your sprint, pull requests and agents. The refresh icon
fetches the two dashboards again. Open links explicitly with the arrow.

Install with the parent repository's install.py. It adds the two HTTPS hosts to
the local manifest and writes nonsecret endpoint, CA and repository settings to
bin/profile.json in the installation package. Do not publish that local copy.

The service runs Python 3, Git worktree list, Agent Routes bar and xdg-open.
It reads the Jira and Bitbucket env files under ~/.config/mcp-atlassian at
request time, uses the configured CA, and performs authenticated GETs only.
A private snapshot under ~/.cache/ryoku/plugins/ryoku-sprint holds issue and PR
details for offline use. The optional agent view reads loaded Codex thread
metadata over the local app-server socket using the Atlassian Python environment
and the Agent Routes display feed. It never requests turns or writes agent data.
No privileged commands, remote changes or background notifications.
