# Fareenn — App Store Connect review checklist

Use the values below as a starting point. Verify every service, privacy answer, and legal detail against the submitted build and the countries where it will be available. Do not treat this checklist as legal or regulatory confirmation.

## App information

| Field | Value |
|---|---|
| App name | Fareenn |
| Bundle ID | `app.fareenn` |
| Primary category | Finance |
| Support URL | https://www.fareenn.com/support |
| Marketing URL | https://www.fareenn.com |
| Privacy Policy URL | https://www.fareenn.com/privacy |
| Terms | https://www.fareenn.com/terms |
| Account deletion | https://www.fareenn.com/data-deletion |
| Support contact | info@fareenn.com |
| Copyright / seller identity | Confirm the correct App Store seller/legal name before submission. |

## Suggested description

Fareenn provides digital wallet and payment features in one app. Depending on your location, account verification, and service availability, you may be able to manage supported balances, send or receive transfers, and make merchant payments.

Available services, fees, limits, and transaction times vary. Review the terms and transaction details shown in the app before confirming a transaction. Digital-asset services involve risk, including possible loss of value.

For help, visit https://www.fareenn.com/support.

## App Review preparation

- Keep the production review environment and sign-in services available for the full review period.
- Add working reviewer credentials and any required verification instructions in App Store Connect's private App Review Information fields. Do not put credentials in this repository or public documentation.
- Explain any KYC steps, supported test flows, expected one-time codes, and how the reviewer can reach a usable state without bypassing production controls.
- Test account deletion from the submitted iOS build. The app provides an in-app deletion request; confirm the page and app wording match the current backend behavior and legally required retention.
- NFC and other hardware-dependent features may not be testable in Simulator. Provide a compatible physical-device test path and explain any required card or second device in the private review notes.
- Confirm each advertised payment, digital-asset, and money-movement feature is available in the submitted build and in every selected storefront. Provide Apple with any required provider, licensing, or compliance information through the appropriate private submission fields.
- Confirm the support mailbox is active and monitored, and that the public policy URLs load without sign-in.
- Confirm transactional email uses a verified Fareenn sender address; the backend deployment may override its repository fallback.
- Confirm the App Store seller name, copyright line, and any legally required operator disclosures. The public pages currently identify the service using the Fareenn brand only; the legal operator and applicable permissions have not been independently confirmed here.

## Sign-in requirement to check

The current iOS sign-in flow uses Google. Review App Store Review Guideline 4.8 before submission: apps that use a third-party sign-in service for the user's primary account may need to offer an equivalent privacy-focused sign-in option, commonly Sign in with Apple, unless an exception applies. Confirm applicability and resolve it before submitting.

## App Privacy questionnaire

Do not copy privacy answers from this file without checking the submitted build, SDKs, backend, and data flows. Review at least:

- Account identifiers and contact details, including Google/Firebase sign-in information.
- Identity-verification documents and any selfie or liveness data.
- Financial and transaction information, including wallet and payment activity.
- Device, diagnostics, and notification-token data collected by the app or SDKs.
- Support messages and attachments.
- Whether any collected data is linked to a user, used for tracking, or shared with service providers.

## Public policy pages

- Privacy: https://www.fareenn.com/privacy
- Terms: https://www.fareenn.com/terms
- Support: https://www.fareenn.com/support
- Account deletion: https://www.fareenn.com/data-deletion
- Risk disclosure: https://www.fareenn.com/disclaimer

Source changes do not update the live website until the site is built and deployed. Recheck all live pages and the App Store metadata after deployment.
