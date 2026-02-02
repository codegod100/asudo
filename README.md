# asudo - Agent Sudo Queue

A tool that allows AI agents to request elevated privileges through a queue that humans can approve or deny.

## Overview

`asudo` provides a sudo-like experience for agents where:
1. **Agent runs `asudo <command>`** - The request is queued and the agent waits
2. **Human runs `asudo --approve`** - Views pending requests and approves/denies them
3. **On approval** - The sudo command runs in the **approver's terminal** (for TTY/password)
4. **Exit code** - Passed back to the agent's waiting process

## Building

```bash
zig build
```

The binary is placed in `./zig-out/bin/asudo`.

## Usage

### Agent Side (Requesting)

```bash
# Queue a sudo request
asudo apt install nginx

# Queue a sudo request with multiple arguments
asudo systemctl restart nginx
```

The agent's process will block until:
- ✅ The request is approved (exits with the command's exit code)
- ❌ The request is denied (exits with code 1)

### Human Side (Approving)

```bash
asudo --approve
# or
asudo -a
```

Output:
```
🔐 Pending asudo requests:
============================================================

[1] ID: 5877cfbb-f004-4963-b5a4-1b317843f0bd
    Command: apt install nginx
    CWD: /home/agent/project
    PID: 12345
    Time: 1770064505 (unix)

============================================================

Enter number to approve, 'd<number>' to deny, or 'q' to quit:
```

- Enter `1` to approve request #1 (runs `sudo apt install nginx`)
- Enter `d1` to deny request #1
- Enter `q` to quit without action

**When approved:**
- The sudo command runs in your (approver's) terminal
- You'll see the password prompt if needed
- stdout/stderr appear in your terminal
- The exit code is passed back to the agent

## Command Line Options

```
Usage: asudo [OPTIONS] <command> [args...]

Queue sudo requests for human approval.

Options:
  --approve, -a    Review and approve/deny pending requests
  --help, -h       Show this help message

Examples:
  asudo apt install nginx    Queue a sudo request
  asudo --approve            Review pending requests
```

## How it Works

```
┌─────────────────────┐         ┌─────────────────────┐
│   Agent Terminal    │         │   Human Terminal    │
├─────────────────────┤         ├─────────────────────┤
│ $ asudo apt install │         │ $ asudo --approve   │
│                     │         │                     │
│ 🔐 Request queued   │         │ [1] apt install ... │
│    Waiting...       │◄───────►│                     │
│                     │  queue  │ Enter: 1            │
│                     │         │                     │
│                     │         │ 🚀 Executing...     │
│                     │         │ [sudo] password:    │
│                     │         │ (output here)       │
│                     │         │ ✅ Done             │
│ ✅ Approved!        │◄────────┤                     │
│ (exit code: 0)      │  status │                     │
└─────────────────────┘         └─────────────────────┘
```

1. **Queue Directory**: Requests stored in `/tmp/asudo/requests/`
2. **Response Directory**: Approval status in `/tmp/asudo/responses/`
3. **Output Directory**: Command output in `/tmp/asudo/output/`
4. **Polling**: Agent polls every 500ms for response
5. **Cleanup**: Files deleted after processing

## Why Output Goes to Approver's Terminal

Linux security prevents transferring sudo privileges between processes. The command **must** run in the approver's terminal because:
- That's where the TTY is for password input
- sudo uses the approver's credentials
- No special system setup required

The agent receives:
- ✅/❌ approval status
- Exit code from the command

## Installation

For system-wide use:

```bash
sudo cp ./zig-out/bin/asudo /usr/local/bin/
```

## Security Considerations

- Queue is in `/tmp/asudo/` (world-readable by default)
- Only the approver's sudo credentials are used
- For production, consider:
  - User-specific queue directories
  - File permission hardening
  - Request signing/verification
  - Audit logging

## License

MIT
