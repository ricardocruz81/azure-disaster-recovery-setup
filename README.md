# Disaster Recovery Setup

## Overview
A reference Azure disaster recovery architecture with geo-replication, automated failover, and documented RTO/RPO targets. Covers Azure SQL geo-replication, paired region deployments, and Azure Traffic Manager.

## RTO / RPO Targets
| Tier | RPO | RTO | Strategy |
|------|-----|-----|----------|
| Critical (Tier 1) | 0 min | 15 min | Active-Active + auto-failover |
| Important (Tier 2) | 1 hour | 4 hours | Active-Passive + geo-replica |
| Standard (Tier 3) | 24 hours | 24 hours | Backup restore |

## Architecture: Active-Passive
```
Primary Region: UK South          Secondary Region: UK West
─────────────────────────         ───────────────────────────
App Service (active)              App Service (warm standby)
Azure SQL Primary          ──▶    Azure SQL Geo-Replica (readable)
Blob Storage (GRS)         ──▶    Paired region auto-replicated
Redis Cache                       Redis Cache (cold)
         │                                  │
         └──────────────────────────────────┘
                        │
              [Azure Traffic Manager]
              (priority routing → primary)
              (auto-failover on health probe fail)
```

## Azure Services
| Service | DR Feature |
|---------|-----------|
| Azure SQL | Active Geo-Replication, Auto-Failover Groups |
| Blob Storage | GRS / RA-GRS (read access geo-redundant) |
| App Service | Deployment slots + Traffic Manager |
| Azure Traffic Manager | Health-probe based DNS failover |
| Azure Key Vault | Geo-replicated secrets (use Premium) |
| Azure Redis Cache | Geo-replication (Premium tier) |

## Folder Structure
```
09-disaster-recovery-setup/
├── bicep/
│   ├── primary-region.bicep
│   ├── secondary-region.bicep
│   └── traffic-manager.bicep
├── scripts/
│   ├── Test-Failover.ps1           # Trigger test failover
│   ├── Invoke-Failover.ps1         # Actual failover procedure
│   └── Revert-Failover.ps1         # Fail back to primary
├── docs/
│   ├── runbook-failover.md         # Step-by-step failover procedure
│   ├── runbook-failback.md         # Step-by-step failback
│   └── dr-test-schedule.md        # Quarterly DR test plan
└── tests/
    └── chaos-test-plan.md          # Azure Chaos Studio test scenarios
```

## Failover Procedure (summary)
See `docs/runbook-failover.md` for full steps:
1. Confirm primary region failure (Traffic Manager health probe)
2. Trigger SQL Failover Group failover (automatic or manual)
3. Update any manual DNS/config pointing to primary
4. Verify application health in secondary region
5. Notify stakeholders

## DR Testing
Quarterly DR test schedule:
- Simulate primary region outage using Azure Chaos Studio
- Validate RTO met (app accessible within target time)
- Validate RPO: check data consistency on replica
- Document results and remediate gaps

## License
MIT
