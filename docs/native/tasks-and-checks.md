# Native Tasks & Checks

The native workspace opens Account Reconciliation on the first sidebar visit. A typed destination sets an explicit section, account, session or upcoming filter before the view appears. Window back and forward restore the destination alongside its filters and selection. The sidebar total uses upcoming attention plus actionable investment rule episodes. The reconciliation segment counts open sessions independently.

## Wails and Go contracts

Wails paths are relative to the sibling NestworthGo repository.

| Capability | Wails entry | Shared Go contract | Native entry |
| --- | --- | --- | --- |
| Workspace, tab and sidebar counts | `frontend/src/features/tasks/TasksPage.tsx`, `useTasksCounts.ts` | `UpcomingActionsRead`, `ListReviewAlertGroupsV2`, `ListReconciliationSessions` | `ChecksNavigation`, `TasksChecksScreen`, Overview count links |
| A1–A2. Open/history list, scope and start | `features/reconciliation/ReconciliationPage.tsx`, `AccountSelection.tsx`, `queries/reconciliation.ts` | Desktop reconciliation `List`, `Get`, `Preview`, `Commit`, `LastSuccess` | `ChecksReconciliation`, `ChecksReconciliationStart`; existing account panel reopens the same session |
| A3–A6. Checkpoint evidence and reviewed writes | `ReconciliationParts.tsx`, `ReconciliationItemGroups.tsx`, `ProductCorrection.tsx` | Shared session actions; guarded adjustment and linked ledger/product plans; the ledger clock resolves optional second-precision evidence time | `AccountReconciliationSheet` shares the account and workbench flows |
| A7. Historical evidence | `ReconciliationPage.tsx` linked changes and recent changes sections | Desktop reconciliation `Links` and `Changes` | Workbench inspector links to existing ledger activity by the authoritative operation ID |
| B1–B4. Alerts, evidence, coverage, suppression, history | `features/investment-review/InvestmentReviewPage.tsx`, `ReviewEvidenceDetails.tsx`, `ReviewEpisodeHistorySheet.tsx` | Desktop liquidity v2 alert, daily evidence, coverage, episode history/events, acknowledgement, suppression and reconcile | `ChecksReview` reuses the unignored page and reads filtered alerts or coverage independently. Separate sheets display evidence and history. |
| B5–B7. Rules | `features/investment-review/ReviewRuleEditor.tsx` | Desktop liquidity `ListReviewRulesV2`, `CreateReviewRuleV2`, `UpdateReviewRuleV2`, `ArchiveReviewRuleV2`, `PreviewReviewRuleV2` | Native rule editor and independent preview |
| C1–C4. Upcoming actions and product receipts | `features/upcoming-actions/UpcomingActionsPage.tsx`, `UpcomingActionList.tsx`, `upcomingActionPresentation.ts` | `UpcomingActions`, existing product detail and reviewed operations; Go supplies dates, groups, counts and targets | Overview links preserve the selected group. The upcoming section extends the Go projection with product and maintenance navigation. |

The Go services own status and count definitions, amounts, bucketing, date semantics, version checks and mutation receipts. A partial or unavailable read cannot establish that nothing needs attention. Product maturity, eligibility, estimated receipt and actual settlement are separate facts. The retained product and maintenance workflows apply to the native schema; removed Available Funds and Reservations entry points are outside the workspace.
