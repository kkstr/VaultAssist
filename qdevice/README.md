# The third vote for the Proxmox cluster

**Not installed yet** (2026-12-24). It was rehearsed on throwaway systems: see [What has been tried](#what-has-been-tried).

The cluster `home` has two nodes, `pve` and `pve2`, with one vote each. A node may only start or change guests with more than half
of all votes, so today either node is stuck as soon as the other is off. The Pi gives a third vote. Then any one of the three can be off.

k asked for this on the Pi (2026-12-24). It is the one exception to "the Pi only monitors". How is Claude's proposal.

## What it changes

| Off | Today, two votes | With the Pi's vote |
| --- | --- | --- |
| Nothing | Fine | Fine, 3 of 3 |
| `pve2` | `pve` can't start or change guests | Fine, 2 of 3 |
| `pve` | `pve2` can't | Fine, 2 of 3. The vault is off all the same, because it runs on `pve` |
| The Pi | Fine | Fine, 2 of 3 |
| The Pi and a node | The node that is left is stuck | The same, and getting out takes one more step: see [Emergency](#emergency) |

- **Guests that run go on running,** even without enough votes. What stops is starting, changing and moving them, and
  "Start at boot". High availability is switched off for all guests, so no node restarts itself over votes.
- **After a power cut** the order doesn't matter. `vault` starts as soon as `pve` and either `pve2` or the Pi are up. A node
  that is up alone waits.
- **If the nodes lose sight of each other** but both see the Pi, only one of them gets its vote.
- **The Pi went off by itself on 2026-12-24 at about 17:50,** and why isn't known. With this set up, that costs nothing by itself. But
  while it is off, a node that goes off too leaves the other stuck, as today. It is a spare, not a reason to trust the Pi more.

## On the Pi

`corosync-qnetd`, from Debian's own packages, using about 13 MB of memory in the rehearsal. It keeps nothing on the SD card but its certificates.

- It listens on `192.168.0.221:5403` only. systemd lets just the two nodes and the Pi itself through to it. The firewall, SSH,
  Tailscale and Docker aren't touched.
- A node also needs the cluster's certificate, which was signed on the Pi.
- Debian's security updates restart it by themselves. That takes a moment, and the nodes have enough votes meanwhile.

**Why not `pvecm qdevice setup`:** Proxmox's command logs in to the Pi as root over SSH. That is closed, and stays closed. The two scripts
do the same steps with the same tools, and the files are carried by hand. The other way is to let `pve`'s key in as root for a
few minutes, from its address only. Nothing is carried then, but it opens root on the machine that is the backup way in, k has to
open and close it, and Proxmox's command leaves its key behind.

## Setting it up

Both nodes on, nothing being moved or backed up. The scripts refuse otherwise. No secret is carried: only certificates and a request.

| | Where, by whom | Command | Votes after it |
| --- | --- | --- | --- |
| 1 | Pi, k | `sudo bash ~/VaultAssist/setup/qdevice.sh`, then the same with `--apply` | 2 of 2 |
| 2 | Claude | Carries `~/qdevice/qnetd-cacert.crt` from the Pi to `/root/qdevice/` on `pve` | 2 of 2 |
| 3 | `pve`, root | `bash qdevice-nodes.sh --request /root/qdevice/qnetd-cacert.crt` | 2 of 2 |
| 4 | Claude | Carries `/root/qdevice/home.crq` from `pve` to `~/qdevice/` on the Pi | 2 of 2 |
| 5 | Pi, k | `sudo bash ~/VaultAssist/setup/qdevice.sh --sign ~/qdevice/home.crq` | 2 of 2 |
| 6 | Claude | Carries `~/qdevice/cluster-home.crt` from the Pi to `/root/qdevice/` on `pve` | 2 of 2 |
| 7 | `pve`, root | `bash qdevice-nodes.sh --join /root/qdevice/cluster-home.crt` | 3 of 3 |
| 8 | Both | Each script without anything after it | 3 of 3 |

After steps 3 and 5, compare the SHA-256 that is shown with the one from the step before.

- **Only step 7 changes the cluster.** Between its two halves there are 2 of 3 votes, which is enough. If three aren't
  reached within about 90 seconds, it goes back to two by itself. If a node or its network fails in that very moment, the
  other is stuck, just as it would be today.
- No step restarts corosync, a node or a guest. The script compares them before and after.
- Keep `qdevice-nodes.sh` in `/root/qdevice` on **both** nodes, for an emergency.

## Taking it back

| After step | How |
| --- | --- |
| 1 or 5 | On the Pi: `sudo bash ~/VaultAssist/setup/qdevice.sh --remove` |
| 3 | On both nodes: `apt purge corosync-qdevice` and `rm -r /etc/corosync/qdevice`. Then the Pi |
| 7 | On `pve`: `bash qdevice-nodes.sh --remove`, with both nodes on. Then the Pi, which refuses before that |

Proxmox's own `pvecm qdevice remove` also works, but its order makes the service fail and restart a few times, and can leave it
marked as failed. Then, on that node: `systemctl reset-failed corosync-qdevice`.

**Before adding a third node,** remove it, and don't set it up again: three nodes have three votes of their own, and Proxmox doesn't
support this with an odd number. **Before taking out a node that still works,** remove it too.

**A node that died for good:** then Proxmox refuses to remove the third vote. With the Pi on, in this order on the node that is left:

```bash
pvecm delnode pve2
pvecm qdevice remove
```

**A new Pi, or a new SD card:** its certificates are new. `--remove` on `pve`, then all steps again.

## Emergency

A node is alone, the Pi and the other node are off, and guests must start. **Turning on either of the two is the better way:** the
votes come back by themselves. If neither can be:

```bash
bash /root/qdevice/qdevice-nodes.sh --alone
```

`pvecm expected 1` alone, which works today, **no longer helps** once the third vote is set up. When the other node is back, on the same
node: `bash /root/qdevice/qdevice-nodes.sh --together`.

## Updates on the nodes

An update of the package `corosync-qdevice` stops its service and doesn't start it again (seen in the rehearsal). The other node keeps all
three votes, and this one keeps 2 of 3, so nothing stops. Afterwards, on that node, unless it is restarted anyway:

```bash
systemctl start corosync-qdevice
```

## Noticing that the vote is gone

Nothing fails when the Pi's vote is missing, so it has to be looked for. The best place is the health report of `pve`, which sees the vote itself. A
check of port 5403 by Gatus would only show that the program listens, and would need the port opened for Docker's network.

The report is a draft: [VaultServer pull request 23](https://github.com/kkstr/VaultServer/pull/23), with
[pull request 15](https://github.com/kkstr/VaultAssist/pull/15) here. To add in `monitor/pve-health.sh`, with
`check_votes` beside the other checks at the end:

```bash
check_votes() {
    local conf=/etc/pve/corosync.conf said have want lost=''
    [ -e "$conf" ] || return 0
    said=$(corosync-quorumtool -s 2>/dev/null) || true # It also fails when votes are short.
    # From the settings, because corosync itself expects fewer after it started alone.
    want=$(awk '/^ *(quorum_)?votes:/ {n += $2} END {print n + 0}' "$conf")
    have=$(awk '/^Total votes:/ {print $3}' <<<"$said")
    [ -n "$have" ] || { wrong votes "can't read the cluster's votes"; return; }
    [ "$have" -lt "$want" ] || return 0
    if grep -q '^ *device *{' "$conf" && ! grep -Eq '^ *0 +1 +Qdevice' <<<"$said"; then lost=", the Pi's is missing"; fi
    wrong votes "cluster has $have of $want votes$lost"
}
```

This was only tried on written-down answers of `corosync-quorumtool`, not on `pve`. It also tells when `pve2` is off, but not when only the service on `pve2` has stopped. As with the other faults, the email comes after about 15 minutes. If the Pi itself is off, nobody is told, as today.

## What has been tried

`setup/test/qdevice.sh` runs all of it on three throwaway systems: two nodes with Proxmox's own corosync 3.2.0-pve1, cluster file system and `pvecm`, the
versions of the real nodes, and a Debian 13 with `corosync-qnetd` 3.0.3-2+deb13u1.

On 2026-12-24, on the main PC in a virtual machine that was thrown away:

| Tried | Seen |
| --- | --- |
| Setting up and taking back | 2 of 2, then 3 of 3, then 2 of 2. Asked about 5 times a second, neither node was without quorum once: over 900 answers each while setting up, over 60 while taking back |
| `--join` while the Pi doesn't answer properly | Back to 2 of 2 by itself |
| `pve2` off, `pve` off | The other has 2 of 3 after 7 to 9 seconds, and can change guests |
| The Pi off | Both nodes 2 of 3, never without quorum |
| The Pi and `pve2` off | `pve` has 1 vote and is stuck. The stand-in for a guest went on. `pvecm expected 1` did nothing, `--alone` helped |
| Power cuts | `pve` alone waits. With the Pi or `pve2` it goes on |
| The nodes don't see each other | `pve` 2 of 3, `pve2` 1 of 3 |
| `pve2` gone for good | The two commands above: 2 of 2, then 1 of 1 |
| Port 5403 | Open for the nodes, closed for another address at home |

**Not shown by it:** real virtual machines (a stand-in process was watched), a real restart of a node with "Start at boot", the Pi's own
hardware and arm64 package, and its Docker and Tailscale beside it.
