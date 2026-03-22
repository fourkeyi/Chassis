# Chassis

A vehicle title and history ledger built on the Stacks blockchain. Chassis provides an immutable, tamper-evident record of a vehicle's full lifecycle — from its first registration at a dealership lot through every odometer reading, accident event, and ownership transfer, all the way to the current last owner.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Contract Architecture](#contract-architecture)
  - [Data Structures](#data-structures)
  - [Roles and Access Control](#roles-and-access-control)
  - [Error Codes](#error-codes)
- [Contract Functions](#contract-functions)
  - [Admin Functions](#admin-functions)
  - [Vehicle Registration](#vehicle-registration)
  - [Odometer Snapshots](#odometer-snapshots)
  - [Accident Reports](#accident-reports)
  - [Title Transfers](#title-transfers)
  - [Read-Only Functions](#read-only-functions)
- [Installation](#installation)
- [Deployment](#deployment)
- [Usage Examples](#usage-examples)
- [Limitations](#limitations)
- [License](#license)

---

## Overview

Chassis solves a long-standing problem in the used vehicle market: the lack of a trustworthy, unfalsifiable vehicle history record. Traditional vehicle history services rely on centralized databases that can be gamed, incomplete, or simply unavailable. By storing all records on-chain, Chassis makes the history of any registered vehicle permanently auditable by anyone.

Every odometer snapshot is validated against the previous reading so that odometer rollback fraud is structurally impossible. Every accident report is timestamped at the Stacks block height at which it was filed. Every title transfer records the seller, the buyer, and the odometer reading at the moment of transfer. The full ownership chain from the originating lot to the current owner is queryable at any time.

---

## Features

- **Immutable vehicle registration** — Each vehicle is registered with a unique 17-character VIN. Duplicate VINs are rejected at the contract level.
- **Odometer rollback prevention** — Every new odometer reading is checked against the last recorded value. Any reading lower than the previous one is rejected with an error.
- **Accident and incident reporting** — Anyone (owner, insurer, body shop, or third party) can file an accident report. Reports carry severity, description, estimated repair cost, and the odometer reading at the time of the incident.
- **Admin report verification** — Admins and the contract owner can mark accident reports as verified, providing a trust signal to future buyers.
- **Full ownership chain** — Every title transfer is stored with the sender, recipient, block height, and odometer reading, producing a complete provenance trail from the originating lot to the current holder.
- **Admin-initiated transfers** — Supports court-ordered or estate-settlement transfers initiated by an authorized admin without requiring the previous owner's signature.
- **Title state management** — The title state (e.g., CLEAN, SALVAGE, REBUILT) can be updated by an admin to reflect real-world title branding events.
- **Vehicle deactivation** — Vehicles that are destroyed, exported, or otherwise retired can be marked inactive, preventing further updates.
- **Role-based access control** — The contract owner can assign ADMIN and AUDITOR roles to other principals, enabling delegated governance without surrendering contract ownership.
- **Global statistics** — A single read-only call returns aggregate counters for all vehicles, snapshots, accidents, and transfers, making off-chain indexing straightforward.

---

## Contract Architecture

### Data Structures

| Map | Key | Description |
|---|---|---|
| `vehicles` | `vehicle-id` | Primary vehicle record including VIN, make, model, year, color, owner, title state, and activity flag |
| `vin-to-id` | `vin` | Reverse lookup from VIN string to internal vehicle-id |
| `odometer-snapshots` | `snapshot-id` | Individual odometer readings with source, recorder, and block height |
| `vehicle-odometer-index` | `vehicle-id` | Ordered list of snapshot IDs belonging to a vehicle (max 200) |
| `latest-odometer` | `vehicle-id` | Cached most-recent odometer entry for fast validation |
| `accident-reports` | `report-id` | Incident records with severity, description, repair cost, and verification status |
| `vehicle-accident-index` | `vehicle-id` | Ordered list of report IDs belonging to a vehicle (max 100) |
| `ownership-transfers` | `transfer-id` | Transfer records with from/to principals, block height, and odometer |
| `vehicle-transfer-index` | `vehicle-id` | Ordered list of transfer IDs belonging to a vehicle (max 100) |
| `roles` | `account` | Role assignments for privileged principals |

Four `uint` data variables act as auto-incrementing nonces for each record type: `vehicle-nonce`, `odometer-nonce`, `accident-nonce`, and `transfer-nonce`.

### Roles and Access Control

| Actor | Capabilities |
|---|---|
| Contract owner | All admin capabilities, plus assigning and revoking roles |
| Admin (`ROLE-ADMIN = u1`) | Deactivate vehicles, update title state, verify accident reports, admin-transfer titles |
| Auditor (`ROLE-AUDITOR = u2`) | Reserved role for future read-enhanced or reporting privileges |
| Current vehicle owner | Add odometer readings, file accident reports, transfer their own title |
| Any principal | File accident reports, call all read-only functions |

### Error Codes

| Code | Constant | Description |
|---|---|---|
| u100 | `ERR-NOT-AUTHORIZED` | Caller lacks permission for this action |
| u101 | `ERR-VEHICLE-EXISTS` | A vehicle with this VIN is already registered |
| u102 | `ERR-VEHICLE-NOT-FOUND` | No vehicle exists for the given vehicle-id |
| u103 | `ERR-NOT-CURRENT-OWNER` | Caller is not the current owner of the vehicle |
| u104 | `ERR-ODOMETER-TOO-LOW` | New mileage value is below the last recorded reading |
| u105 | `ERR-VEHICLE-INACTIVE` | Vehicle has been deactivated and cannot be updated |
| u106 | `ERR-INVALID-VIN` | Year value falls outside the accepted range (1885–2100) |
| u107 | `ERR-INVALID-ODOMETER` | Reserved for future odometer format validation |
| u108 | `ERR-TRANSFER-TO-SELF` | Sender and recipient are the same principal |
| u109 | `ERR-REPORT-NOT-FOUND` | No accident report exists for the given report-id |
| u110 | `ERR-SNAPSHOT-NOT-FOUND` | No odometer snapshot exists for the given snapshot-id |
| u111 | `ERR-MAX-LENGTH-EXCEEDED` | An index list has reached its maximum capacity |

---

## Contract Functions

### Admin Functions

#### `assign-role`

```clarity
(assign-role (account principal) (role uint))
```

Assigns either `ROLE-ADMIN (u1)` or `ROLE-AUDITOR (u2)` to the given principal. Only the contract owner may call this function. Passing any role value other than `u1` or `u2` returns `ERR-NOT-AUTHORIZED`.

| Parameter | Type | Description |
|---|---|---|
| `account` | `principal` | The principal to receive the role |
| `role` | `uint` | `u1` for admin, `u2` for auditor |

Returns `(ok true)` on success.

---

#### `revoke-role`

```clarity
(revoke-role (account principal))
```

Removes any role assignment from the given principal. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `account` | `principal` | The principal whose role should be removed |

Returns `(ok true)` on success.

---

#### `deactivate-vehicle`

```clarity
(deactivate-vehicle (vehicle-id uint))
```

Marks a vehicle as inactive. Inactive vehicles reject all further odometer, accident, and transfer operations. Intended for vehicles that are destroyed, written off as total losses, or permanently exported. Requires admin or contract owner.

| Parameter | Type | Description |
|---|---|---|
| `vehicle-id` | `uint` | Internal ID of the vehicle to deactivate |

Returns `(ok true)` on success.

---

#### `update-title-state`

```clarity
(update-title-state (vehicle-id uint) (new-state (string-ascii 16)))
```

Updates the title branding string on a vehicle record. Common values include `"CLEAN"`, `"SALVAGE"`, `"REBUILT"`, and `"PARTS-ONLY"`, though the contract accepts any string up to 16 ASCII characters. Requires admin or contract owner.

| Parameter | Type | Description |
|---|---|---|
| `vehicle-id` | `uint` | Internal ID of the vehicle |
| `new-state` | `string-ascii 16` | The new title state label |

Returns `(ok true)` on success.

---

#### `verify-accident-report`

```clarity
(verify-accident-report (report-id uint))
```

Sets `is-verified` to `true` and records `tx-sender` as `verified-by` on the specified accident report. Provides a trusted signal that an admin has reviewed and confirmed the report's accuracy. Requires admin or contract owner.

| Parameter | Type | Description |
|---|---|---|
| `report-id` | `uint` | ID of the accident report to verify |

Returns `(ok true)` on success.

---

### Vehicle Registration

#### `register-vehicle`

```clarity
(register-vehicle
  (vin         (string-ascii 17))
  (make        (string-ascii 64))
  (model       (string-ascii 64))
  (year        uint)
  (color       (string-ascii 32))
  (title-state (string-ascii 16))
  (init-miles  uint))
```

Registers a new vehicle on the ledger. The calling principal becomes both the `origin-lot` (permanent, never changes) and the initial `current-owner`. An initial odometer snapshot is automatically created with source `"REGISTRATION"`.

| Parameter | Type | Description |
|---|---|---|
| `vin` | `string-ascii 17` | Exactly 17-character Vehicle Identification Number |
| `make` | `string-ascii 64` | Manufacturer name (e.g., `"Toyota"`) |
| `model` | `string-ascii 64` | Model name (e.g., `"Camry"`) |
| `year` | `uint` | Model year; must be greater than `1885` and no more than `2100` |
| `color` | `string-ascii 32` | Exterior color description |
| `title-state` | `string-ascii 16` | Initial title branding (e.g., `"CLEAN"`) |
| `init-miles` | `uint` | Odometer reading at time of registration |

Returns `(ok vehicle-id)` where `vehicle-id` is the new internal identifier.

---

### Odometer Snapshots

#### `add-odometer-reading`

```clarity
(add-odometer-reading
  (vehicle-id uint)
  (miles      uint)
  (source     (string-ascii 64))
  (notes      (string-ascii 256)))
```

Records a new odometer snapshot for an active vehicle. The new mileage must be greater than or equal to the last recorded value. Only the current owner or an admin may submit a reading.

| Parameter | Type | Description |
|---|---|---|
| `vehicle-id` | `uint` | Internal vehicle ID |
| `miles` | `uint` | Current odometer reading in miles |
| `source` | `string-ascii 64` | Origin of the reading (e.g., `"INSPECTION"`, `"DEALER"`, `"OWNER"`) |
| `notes` | `string-ascii 256` | Free-text notes about the reading |

Returns `(ok snapshot-id)` on success.

---

### Accident Reports

#### `file-accident-report`

```clarity
(file-accident-report
  (vehicle-id     uint)
  (severity       (string-ascii 16))
  (description    (string-ascii 256))
  (repair-cost    uint)
  (odometer-miles uint))
```

Files an accident or incident report against an active vehicle. Any principal may call this function — ownership of the vehicle is not required. The odometer reading at the time of the incident must be greater than or equal to the last recorded odometer value. Reports are created in an unverified state; an admin must call `verify-accident-report` separately.

| Parameter | Type | Description |
|---|---|---|
| `vehicle-id` | `uint` | Internal vehicle ID |
| `severity` | `string-ascii 16` | Incident severity: `"MINOR"`, `"MODERATE"`, `"MAJOR"`, or `"TOTAL-LOSS"` |
| `description` | `string-ascii 256` | Human-readable description of the incident |
| `repair-cost` | `uint` | Estimated or actual repair cost in micro-STX; use `u0` if unknown or not repaired |
| `odometer-miles` | `uint` | Odometer reading at the time of the incident |

Returns `(ok report-id)` on success.

---

### Title Transfers

#### `transfer-title`

```clarity
(transfer-title
  (vehicle-id uint)
  (new-owner  principal)
  (odometer   uint)
  (notes      (string-ascii 256)))
```

Transfers ownership of a vehicle from the calling principal to a new owner. Only the current owner may initiate this transfer. An odometer reading at the time of transfer is required and must not roll back the counter. Both an odometer snapshot (source: `"TITLE-TRANSFER"`) and an ownership transfer record are created atomically.

| Parameter | Type | Description |
|---|---|---|
| `vehicle-id` | `uint` | Internal vehicle ID |
| `new-owner` | `principal` | The principal receiving ownership |
| `odometer` | `uint` | Odometer reading at the point of transfer |
| `notes` | `string-ascii 256` | Optional notes about the transfer |

Returns `(ok transfer-id)` on success.

---

#### `admin-transfer-title`

```clarity
(admin-transfer-title
  (vehicle-id uint)
  (new-owner  principal)
  (odometer   uint)
  (notes      (string-ascii 256)))
```

Performs a title transfer without requiring the current owner's signature. Intended for legally mandated scenarios such as court orders, estate settlements, repossessions, or corrections. Requires admin or contract owner. The previous owner's principal is captured in the transfer record for auditability.

| Parameter | Type | Description |
|---|---|---|
| `vehicle-id` | `uint` | Internal vehicle ID |
| `new-owner` | `principal` | The principal receiving ownership |
| `odometer` | `uint` | Odometer reading at the point of transfer |
| `notes` | `string-ascii 256` | Notes explaining the reason for the admin transfer |

Returns `(ok transfer-id)` on success.

---

### Read-Only Functions

#### `get-vehicle`

```clarity
(get-vehicle (vehicle-id uint))
```

Returns the full vehicle record for the given internal ID, or `none` if not found.

---

#### `get-vehicle-id-by-vin`

```clarity
(get-vehicle-id-by-vin (vin (string-ascii 17)))
```

Resolves a VIN string to its internal `vehicle-id`. Returns `none` if the VIN is not registered.

---

#### `get-vehicle-by-vin`

```clarity
(get-vehicle-by-vin (vin (string-ascii 17)))
```

Convenience function that returns the full vehicle record directly from a VIN string. Combines `get-vehicle-id-by-vin` and `get-vehicle` in a single call. Returns `none` if the VIN is not found.

---

#### `get-odometer-snapshot`

```clarity
(get-odometer-snapshot (snapshot-id uint))
```

Returns a single odometer snapshot record by its ID, or `none` if not found.

---

#### `get-latest-odometer`

```clarity
(get-latest-odometer (vehicle-id uint))
```

Returns the most recent odometer entry for a vehicle, including the snapshot ID, mileage, and block height. Returns `none` if no reading exists.

---

#### `get-vehicle-odometer-index`

```clarity
(get-vehicle-odometer-index (vehicle-id uint))
```

Returns the ordered list of all snapshot IDs recorded for a vehicle along with a count. Returns an empty list and count of `u0` if no snapshots exist.

---

#### `get-accident-report`

```clarity
(get-accident-report (report-id uint))
```

Returns a single accident report by its ID, or `none` if not found.

---

#### `get-vehicle-accident-index`

```clarity
(get-vehicle-accident-index (vehicle-id uint))
```

Returns the ordered list of all accident report IDs for a vehicle along with a count.

---

#### `get-ownership-transfer`

```clarity
(get-ownership-transfer (transfer-id uint))
```

Returns a single ownership transfer record by its ID, or `none` if not found.

---

#### `get-vehicle-transfer-index`

```clarity
(get-vehicle-transfer-index (vehicle-id uint))
```

Returns the ordered list of all transfer IDs for a vehicle along with a count. This list represents the complete ownership chain.

---

#### `get-accident-count`

```clarity
(get-accident-count (vehicle-id uint))
```

Returns the total number of accident reports filed for a vehicle as a `uint`.

---

#### `get-transfer-count`

```clarity
(get-transfer-count (vehicle-id uint))
```

Returns the total number of ownership transfers recorded for a vehicle as a `uint`.

---

#### `get-snapshot-count`

```clarity
(get-snapshot-count (vehicle-id uint))
```

Returns the total number of odometer snapshots recorded for a vehicle as a `uint`.

---

#### `is-current-owner`

```clarity
(is-current-owner (vehicle-id uint) (account principal))
```

Returns `true` if the given principal is the current owner of the vehicle, `false` otherwise.

---

#### `get-role`

```clarity
(get-role (account principal))
```

Returns the role map entry for the given principal, or `none` if no role has been assigned.

---

#### `get-stats`

```clarity
(get-stats)
```

Returns a tuple of global counters useful for off-chain indexers and dashboards:

```clarity
{
  total-vehicles:  uint,
  total-snapshots: uint,
  total-accidents: uint,
  total-transfers: uint
}
```

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0.0 or later
- [Node.js](https://nodejs.org/) v18 or later (optional, for off-chain tooling)
- [Stacks CLI](https://github.com/hirosystems/stacks.js) (optional, for deployment scripting)

### Install Clarinet

On macOS with Homebrew:

```bash
brew install clarinet
```

On Linux or Windows via Cargo:

```bash
cargo install clarinet
```

Verify the installation:

```bash
clarinet --version
```

### Clone the Repository

```bash
git clone https://github.com/your-org/chassis.git
cd chassis
```

### Initialize the Clarinet Project

If starting from scratch rather than cloning:

```bash
clarinet new chassis
cd chassis
```

Place the contract file at `contracts/chassis.clar`. Then register it in `Clarinet.toml`:

```toml
[contracts.chassis]
path = "contracts/chassis.clar"
clarity_version = 2
epoch = "2.5"
```

### Run Tests

```bash
clarinet test
```

### Open the Clarinet Console

The console provides an interactive REPL against a local simulated Stacks chain:

```bash
clarinet console
```

---

## Deployment

### Local Development (Devnet)

Start a local Stacks devnet (requires Docker):

```bash
clarinet devnet start
```

Clarinet will automatically deploy all contracts listed in `Clarinet.toml` to the devnet. The deployer address and private key are configured in `settings/Devnet.toml`.

### Testnet Deployment

1. Generate or import a Stacks testnet wallet and fund it with testnet STX from the [Stacks testnet faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

2. Configure your deployer account in `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase goes here"
```

3. Deploy using the Clarinet CLI:

```bash
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

Clarinet will output the deployed contract address in the format `ST1XXXX...XXXX.chassis`.

### Mainnet Deployment

1. Ensure your mainnet wallet holds sufficient STX to cover transaction fees.

2. Configure your deployer account in `settings/Mainnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase goes here"
```

3. Generate and review the deployment plan before applying:

```bash
clarinet deployments generate --mainnet
```

Review the generated plan in `deployments/default.mainnet-plan.yaml`, then apply:

```bash
clarinet deployments apply --mainnet
```

4. Confirm deployment by looking up the contract on the [Stacks Explorer](https://explorer.hiro.so/).

### Post-Deployment Setup

After deploying, the contract owner should assign admin roles to trusted operators:

```clarity
(contract-call? .chassis assign-role 'SP... u1)
```

Register the originating dealership or lot as the first vehicle entry:

```clarity
(contract-call? .chassis register-vehicle
  "1HGBH41JXMN109186"
  "Honda"
  "Accord"
  u2024
  "Lunar Silver Metallic"
  "CLEAN"
  u12)
```

---

## Usage Examples

All examples assume an interactive Clarinet console session (`clarinet console`) or an equivalent RPC call against a deployed instance.

### Register a Vehicle

```clarity
(contract-call? .chassis register-vehicle
  "1HGBH41JXMN109186"
  "Honda"
  "Accord"
  u2024
  "Midnight Blue"
  "CLEAN"
  u0)
```

### Record an Odometer Reading

```clarity
(contract-call? .chassis add-odometer-reading
  u0
  u15230
  "OWNER"
  "Annual inspection odometer capture")
```

### File an Accident Report

```clarity
(contract-call? .chassis file-accident-report
  u0
  "MODERATE"
  "Rear-end collision at low speed. Bumper and trunk damage."
  u340000000
  u15100)
```

### Transfer a Title

```clarity
(contract-call? .chassis transfer-title
  u0
  'SP2J6ZY48GV1EZ5V2V5RB9MP66SW86PYKKNRV9EJ7
  u23400
  "Private sale between individuals")
```

### Look Up a Vehicle by VIN

```clarity
(contract-call? .chassis get-vehicle-by-vin "1HGBH41JXMN109186")
```

### Get Protocol Statistics

```clarity
(contract-call? .chassis get-stats)
```

---

## Limitations

- **Index capacity** — Each vehicle supports at most 200 odometer snapshots, 100 accident reports, and 100 ownership transfers. Vehicles that exceed these limits will have further writes rejected. Consider these bounds when planning long-lived, high-activity fleet vehicles.
- **No on-chain document storage** — The contract stores structured metadata only. Supporting documents such as repair invoices, police reports, or title scans should be stored off-chain (e.g., IPFS) with their content hashes referenced in description or notes fields.
- **Odometer unit convention** — The contract stores odometer values as unsigned integers with no enforced unit. Callers should agree on a convention (miles or kilometers) at the application layer before registration and enforce it consistently.
- **String validation** — Beyond length limits enforced by Clarity type annotations and the year range check, the contract does not validate the semantic content of strings such as VIN format checksum, severity labels, or title state values. Input validation should be performed by the calling application.
- **No STX transfers** — The contract is a pure data ledger. It does not custody, escrow, or transfer any STX as part of title transfer operations. Payment flows must be handled separately.
- **Role granularity** — The `ROLE-AUDITOR` role is reserved but not currently wired to any distinct permissions. Future contract upgrades may activate auditor-specific capabilities.

---

## License

This project is released under the MIT License. See `LICENSE` for full terms.