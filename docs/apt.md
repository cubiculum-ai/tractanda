# Signed Debian preview channel

The preview repository serves `.deb` packages for `amd64` and `arm64`. Kali Rolling is the Linux build baseline. A clean Debian 13.7 arm64 installation can authenticate the repository, but its libraries are too old for poc.20-1, including the required glibc 2.43 and OpenSSL 3.6.5. Use `apt-get -s install tractanda` to check the dependencies on your distribution. [Signed repository](https://cubiculum-ai.github.io/tractanda/) · [Installation guide](install.md)

The repository contains package bytes under `/apt/pool/`, signed metadata under `/apt/dists/preview/`, and the dedicated public archive key. Package installation preserves an existing compatible store. Cluster enrollment is a separate operation.

Download the public key, inspect its complete fingerprint, and compare it with [the reviewed fingerprint](apt/fingerprint.txt) in the release's source before installing it. The archive key is separate from GitHub and Apple signing identities.

```sh
curl --fail --location --output tractanda-archive-keyring.asc \
  https://cubiculum-ai.github.io/tractanda/apt/tractanda-archive-keyring.asc
gpg --show-keys --fingerprint tractanda-archive-keyring.asc
sudo install -d -m 0755 /etc/apt/keyrings
sudo install -m 0644 tractanda-archive-keyring.asc /etc/apt/keyrings/tractanda-archive-keyring.asc
sudo tee /etc/apt/sources.list.d/tractanda.sources >/dev/null <<'EOF'
Types: deb
URIs: https://cubiculum-ai.github.io/tractanda/apt/
Suites: preview
Components: main
Signed-By: /etc/apt/keyrings/tractanda-archive-keyring.asc
EOF
sudo apt update
apt-cache policy tractanda
sudo apt install tractanda
```

APT selects the host architecture. This source trusts only its named archive key and uses normal signature, index and package hash validation. Never use `trusted=yes`, disable authentication, or ignore an expired or invalid signature. To update only Tractanda, refresh and inspect the current authenticated candidate, then request an upgrade of that installed package:

```sh
sudo apt update
apt-cache policy tractanda
sudo apt install --only-upgrade tractanda
```

This uses the current APT source and package cache and targets Tractanda instead of requesting a system-wide upgrade. The preview channel does not install an unattended-upgrades policy.

For the first transition from an installed legacy package whose `prerm` stops before the incoming `preinst`, complete the authenticated candidate preflight described in [installation](install.md) before the `--only-upgrade` command. An already installed hook cannot be made to run new checks retroactively.

The site publishes a complete signed snapshot with SHA-256 by-hash indexes. Retention is bounded to the current version and at most one previous version when they fit the site budget. Direct GitHub release assets remain available with release checksums. A key rotation is an explicit reviewed operation. Verify the new full fingerprint through a trusted source, then replace the per-source key file. Package builds never generate a fresh production key.

For a maintainer key rotation, commit the reviewed new public key and fingerprint, select its existing private signing identity, and set the local release configuration's `aptPreviousPublicKey` and `aptPreviousFingerprint` to the reviewed old public key and its complete fingerprint. These paired public inputs permit verification and bounded retention of the preceding signed snapshot. New metadata is signed only with the newly selected key. After that rotation release is published, remove the previous-key override; ordinary builds reuse the current key. Existing APT clients must receive the verified new public key before updating to metadata signed by it.

For maintainers, `scripts/apt-repository.py` builds from the two admitted release `.deb` files. The private key stays in a protected local GnuPG home or existing agent; only its public export and signed output are uploaded. `apt-site.tar.gz` is a release asset, covered by `SHA256SUMS`. The Pages workflow verifies that archive, the pinned source key and all signed metadata/package hashes before deploying the manual and APT subtree together. No package bytes or private signing material are committed to Git.

New preview metadata has a signed `Date` and omits `Valid-Until` by default. This lets APT use the signed snapshot between releases without a repository expiration date. Signature and hash verification and the signing key's own expiration still apply. Omitting the metadata deadline also means default APT clients have no age limit against replay of an older, correctly signed snapshot. Clients that need a deadline can set `Valid-Until-Max` in the Tractanda source entry, measured in seconds from the signed `Date`.

Maintainers can set `aptValidUntilDays` to a positive integer in the local release configuration. For a direct repository build or metadata refresh, use `--valid-until-days DAYS`. Previously published packages can be retained after their metadata deadline where space permits. The retention step verifies the old signatures and hashes before the packages are indexed under freshly signed metadata.

To refresh the signed date or deadline of an existing release, start from the authenticated, extracted `apt-site.tar.gz` for that tag. Use the existing signing identity to generate only the three metadata files into a new directory.

```sh
python3 scripts/apt-repository.py refresh-metadata \
  --root /path/to/extracted/apt \
  --output "docs/apt/refresh/$RELEASE_TAG" \
  --fingerprint "$(cat docs/apt/fingerprint.txt)" \
  --public-key docs/apt/tractanda-archive-keyring.asc
```

Commit those three small files on the Pages source branch and dispatch the Pages workflow. It verifies the original asset checksum and both sets of signatures, then applies the files only to the selected tag. The signed `Date` must advance, and all signed fields other than `Date` and `Valid-Until` must match. GitHub release downloads and their checksums remain available with their original bytes.

Pages deployment runs only after a release is published or an explicit maintainer workflow dispatch. An ordinary source push does not deploy a half-prepared site. Explicit dispatch before the first signed APT release can publish the manual alone; it does not invent an APT channel. Later manual dispatches download and verify the existing signed APT snapshot, preserving both parts of the site.
