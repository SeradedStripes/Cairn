# Config

Cairn reads `/etc/cairn/config.json` by default.
Set `CAIRN_CONFIG` to load a different file.
A missing default file is fine, but a missing file named by `CAIRN_CONFIG` is an error.

Environment variables override values from the file.

| Variable | Field |
| --- | --- |
| `CAIRN_CONTAINERD_SOCKET` | `containerd_socket` |
| `CAIRN_NERDCTL` | `nerdctl_bin` |
| `CAIRN_DATA_DIR` | `data_dir` |
| `CAIRN_RQLITE_ADDR` | `rqlite_addr` |

Example:

```json
{
  "containerd_socket": "/run/containerd/containerd.sock",
  "nerdctl_bin": "nerdctl",
  "data_dir": "/var/lib/cairn",
  "rqlite_addr": "http://127.0.0.1:4001",
  "flags": {
    "proxy": true
  }
}
```

Feature flags are a boolean map.
Read them with `Config.enabled(name)`.
An unset flag is disabled.
