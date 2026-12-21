# Taxonomy

Hosts are named binomially after dwarf tarantulas (Theraphosidae). The genus
is the role, and the host's `genus` in `modules/topology.nix`; the specific
epithet is the hostname.

A genus is also a host group: `colmena apply --on @cyriocosmus` deploys both
Sparks, and SSH login rules and their tests name sources by genus
(`homelab.ssh.logins`, `tests/access-policy.nix`).

| Role | Genus | Species (host) | Why |
| --- | --- | --- | --- |
| Lab | *Typhochlaena* | *T. seladonia* | Lives in a silk retreat behind a trapdoor under tree bark; the lab is the door everything passes through. |
| NAS | *Hapalotremus* | *H. albipes* | Its genus burrows in the high Andes, one species above 4,400 m: cold storage. |
| Workstation | *Homoeomma* | *H. chilense* | The one you live with. |
| Control deck | *Hapalopus* | *H. vangoghi* | Bold display dwarfs; *H. vangoghi* is named for Vincent van Gogh. |
| Sparks | *Cyriocosmus* | *C. leetzi*, *C. elegans* | Dwarf tigers, among the smallest tarantulas, on the biggest compute. |

## Adding a host

- Same role: take an unused species of that role's genus.
- New role: pick a new dwarf genus with enough species to grow into.
- Epithets must be unique across the fleet, since they are the hostname.
- Check the name is still valid in the
  [World Spider Catalog](https://wsc.nmbe.ch/); *Homoeomma* in particular
  was revised in 2026.

Unused species:

- *Typhochlaena*: `curumim`, `costae`, `amma`, `paschoali`
- *Hapalotremus*: `major`, `apasanka`, `hananqheswa`, `kaderkai`
- *Homoeomma*: `familiare`, `uruguayense`, `montanum`
- *Hapalopus*: `formosus`, `coloratus`, `triseriatus`, `guerreroi`, `nigriventris`, `platnicki`, `planetearth`
- *Cyriocosmus*: `ritae`, `bertae`, `pribiki`, `sellatus`
