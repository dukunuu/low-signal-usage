# Mistral Vibe subscription tracking

Primary-source reference: Mistral's `mistralai/mistral-vibe`, release **v3.1.0** (`c96a6dbb34d34f8a868b3f67b279ecabbf1aa616`). No authenticated account requests were used for this investigation.

## Usage data

- Vibe's own billing reader requests **`GET /v1/billing/budget`** on its Mistral platform base. The subscription allowance is **`vibe_budget`**, not `api_budget`. The budget response includes `usage_percentage`, `initial_budget`, `currency`, optional `reset_at`, and optional `payg_enabled` (`currency` is present in the first-party billing-response fixture, although Vibe's own reduced read model does not retain it). Source: [`_billing.py`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/app_server/_billing.py).
- The first-party tests include a concrete response with `vibe_budget.usage_percentage: 42.5`, `initial_budget: 300.0`, and an ISO-8601 reset. Requests use `Authorization: Bearer <credential>`. Source: [`test_billing.py`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/tests/app_server/test_billing.py).
- This is a **monthly** allowance. Usage above 100% is possible. Vibe hides the gauge when the budget is absent or its initial amount is nonpositive. Pay-as-you-go means usage beyond the allowance can be billed. Sources: [`models.py`, `AccountBudgetView`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/app_server/models.py), [`_account.py`, `_budget_view`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/app_server/_account.py).
- The budget route requires **`see_org_inference_usage`**; a 403 can mean insufficient permissions rather than an expired login. Self-hosted platforms may not expose billing. Source: [`_billing.py`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/app_server/_billing.py).

## Credentials

- Vibe reads `MISTRAL_API_KEY` from its environment and OS Keychain. The current Keychain service is **`ai.mistral.vibe`**, account **`MISTRAL_API_KEY`**; the Python implementation also recognizes the legacy service **`vibe`**. Sources: [`credentials/mod.rs`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/cli-rust/src/credentials/mod.rs), [`utils/keyring.py`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/utils/keyring.py).
- Vibe loads `$VIBE_HOME/.env`, normally `~/.vibe/.env`. Nonempty environment values take precedence. Sources: [`credentials/dotenv.rs`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/cli-rust/src/credentials/dotenv.rs), [`utils/vibe_home.py`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/utils/vibe_home.py).
- Experimental CLI OIDC is a different credential mechanism, with token refresh and tenant selection; it is not an API key in `.env`. This implementation supports the subscription API-key flow, not experimental OIDC or custom/self-hosted endpoints. Sources: [`_oidc_credentials.py`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/setup/auth/_oidc_credentials.py), [`_oidc_platform_credentials.py`](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/setup/auth/_oidc_platform_credentials.py).

## Implementation choices

- Read only `vibe_budget`; never infer subscription utilization from API spend or local token logs.
- Preserve over-100% labels, clamp progress bar widths only, and show pay-as-you-go warnings when returned.
- For a positive initial budget and known ISO currency, derive used money as `initial_budget × usage_percentage / 100` and remaining as `max(0, initial_budget − used)`. Preserve the provider's currency; never assume USD, convert currencies, or subtract locally estimated request costs. Report any amount beyond the included allowance separately.
- Show the current-plan allowance in Limits only. Activity retains local token/cost history without a duplicate plan balance, keeping billing periods separate from activity date filters. Omit monetary balances when currency is absent/unknown or a plan check fails; retain percentage-only support for older responses. The amount is included allowance, not the subscription fee or an invoice.
- Distinguish no allowance (`null`/nonpositive budget) from malformed responses and permission failures.
- Poll every two minutes, honor shared rate-limit backoff, and send credentials only to `https://api.mistral.ai/v1/billing/budget`. Do not follow redirects, execute `.env`, or rotate credentials.
