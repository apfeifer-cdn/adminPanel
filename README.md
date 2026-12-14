# B2B Account Admin Panel

SFDX source for the CapsDirect / DRI DUCK B2B Commerce (LWR) account admin panel:
account admins on the storefront can add, invite, and manage buyers on their own
Account — the **Admin**, **Can Purchase**, **See All Orders**, and **Financial
Access** toggles plus **Invite** — with every action written to an append-only
`Admin_Audit__c` log.

## How it works: Contact-level, not User-level

The panel manages access **on the Contact record only**:

- Each permission toggle flips a checkbox field on the target Contact.
- **Invite** writes the site's commerce-status picklist (for example
  `Caps_Direct_Commerce_Status__c = Approved`). The org's `ContactTrigger`
  reacts to that after-update transition and calls
  `CommerceUserCreationHandler`, which creates the storefront User (`@future`)
  and assigns the site's buyer permission set group.
- `Is_Account_Admin__c` is synced to the `B2B_Account_Admin` permission set by
  the same trigger (`ContactAdminSyncAsync`).

The panel itself never touches `PermissionSetAssignment`, Buyer Groups, or
User provisioning. The only User-level operations left are deactivate,
reactivate, and password reset.

The field API names and status values are **Experience Builder properties** on
the `b2bAccountUsers` component, so each store's page points at its own fields:

| Builder property               | Caps Direct site                  | DRI DUCK site                        |
|--------------------------------|-----------------------------------|--------------------------------------|
| Commerce status field          | `Caps_Direct_Commerce_Status__c`  | `DRI_DUCK_Commerce_Status__c`        |
| Approved status value          | `Approved`                        | `Approved`                           |
| Revoked status value           | blank (clears the field)          | blank (clears the field)             |
| Admin field                    | `Is_Account_Admin__c`             | `Is_Account_Admin__c`                |
| Can Purchase field             | Places Orders - Caps Direct       | Places Orders - DRI DUCK Wholesale   |
| Can See All Orders field       | `Can_View_All_Orders__c`          | `Can_View_All_Orders__c`             |
| Financial Access field         | `Is_Finance_User__c`              | `Is_Finance_User__c`                 |
| DRI company                    | `CDN`                             | `DDT`                                |

**DRI company** fills the org's required multi-select
`Contact.Associated_DRI_Companies__c`. It has no default on purpose: until it
is set, **Add user** is refused with "The DRI company for this site is not
configured", rather than tagging new buyers with the wrong company. **Add
user** gives a new Contact exactly this value; **Add user** on an existing
Contact and **Invite** add it to the Contact's companies and keep the others,
so a buyer of both stores stays in both. Cancel invite and Deactivate never
remove a company. The value is checked against the field's active picklist
values on every call. In an org without the field, the setting is ignored.

There is also a **Users per page** property (default 25). The table shows that
many rows and a *Show more* button reveals the next page. Rows are ordered with
active users first (by name), then everyone else — inactive users, pending
invites, uninvited contacts — by most recently modified.

The defaults in the component are the Caps Direct values, with the Can Purchase
default guessed as `Places_Orders_Caps_Direct__c`; set the real API names of the
two Places Orders checkboxes in Builder on each site.

Each toggle writes **only its own field** — there is no cascade (granting Admin
does not turn on Can Purchase or See All Orders). Financial access toggles
`Is_Finance_User__c` today; the permission set sync for it is disabled in the
org trigger until it is enabled later.

Requirements for the configured fields:

- Flag fields must exist on Contact and be **Checkbox** fields; the status
  field must be a **Picklist**.
- The `B2B_Account_Admin` permission set (or the buyer profile) must grant
  **Read and Edit** field-level security on each one. The Apex validates FLS
  via describe and rejects writes the running user isn't allowed to make. This
  repo only ships FLS for the three fields it defines
  (`Is_Account_Admin__c`, `Can_View_All_Orders__c`, `Is_Finance_User__c`);
  add the status picklists and Places Orders checkboxes to the permission set
  in the org.

### Admin and Financial access are granted after the user exists

The permission sets behind Admin and Financial access are assigned by the
org's trigger, which only acts on Contacts that already have a User. A
brand-new Contact has none, so the Add user form doesn't offer those two
toggles and the server rejects them at creation with "Create the user first,
then set them as an admin from their row once they are Active." Can purchase
and See all orders are plain Contact flags and can be set at creation.

### Add user does three separate DMLs

The trigger only provisions users on an **after-update** transition into
Approved, so **Add user** is deliberately split:

1. Insert the Contact (first name, last name, **email**; reused if a Contact
   with that email already exists on the Account).
2. Update the status field to the approved value — the transition the trigger
   reacts to.
3. Update the four permission flags.

The flags written here (Can purchase, See all orders) drive no permission
set, so their order relative to user creation doesn't matter.

Other actions:

- **Invite** on an existing Contact (one that has an email) writes the approved
  value. **Add email** writes `Contact.Email` for Contacts that have none.
- **Cancel invite** writes the revoked value for a Contact whose approval
  hasn't produced a User (for example because `CommerceUserCreationHandler`
  uses the email as the Username and it was already taken). Fix the email and
  invite again.
- **Deactivate** writes the revoked value and deactivates the User;
  **Reactivate** writes the approved value again (the user-creation handler is
  idempotent and just re-asserts the permission set group) and reactivates the
  User.
- The panel no longer sends any invite or welcome email; that is handled by
  the org's user-creation process. **Reset password** remains for active users.

### Status column

| Status          | Meaning                                              | Actions offered                     |
|-----------------|------------------------------------------------------|-------------------------------------|
| Active          | Storefront User exists and is active                 | Reset password, Deactivate          |
| Inactive        | Storefront User exists and is inactive               | Reactivate                          |
| Invite pending  | Status is the approved value, no User yet           | Cancel invite                       |
| Not invited     | Status is not the approved value, no User            | Invite (needs an email)             |

The remaining User-level actions (deactivate, reactivate, password reset) read
the User record read-only; everything else is Contact DML.

### Security

- **Gate:** the running user's own Contact must have `Is_Account_Admin__c` =
  true. This is hard-coded in `B2BAccountAdminService.ADMIN_GATE_FIELD` and is
  deliberately *not* driven by the Builder property — otherwise a caller could
  name any checkbox that happens to be true on their Contact. Apex class access
  (granted by `B2B_Account_Admin`) is enforced by the platform on top of that.
- Every target Contact/User must belong to the caller's Account.
- Every client-supplied field name is resolved against the Contact describe
  (must exist, be the right type, be readable, and for writes be updateable by
  the running user) before it is used in dynamic SOQL or `SObject.put`.
- Admins can't deactivate themselves, reset their own password, or remove their
  own Admin flag from the panel.

## Layout

```
force-app/main/default/
  classes/            B2BAccountAdminController(+Test), B2BAccountAdminService(+Test),
                      B2BAccountAdminTestUtils, B2BAuditService,
                      ContactAdminSyncAsync, FinancialAccessController, FinancialAccessSyncAsync
  lwc/                b2bAccountUsers, b2bAccountUserForm, b2bAuditLog
  flexipages/         Account_Admin
  objects/            Admin_Audit__c (+fields)
  permissionsetgroups/ DRI_DUCK_Buyer, force__Commerce_Buyer
```

Lives in the org, not in this repo (the code depends on it): the Contact fields
`Is_Account_Admin__c`, `Can_View_All_Orders__c`, `Is_Finance_User__c`, the
per-site status picklists and Places Orders checkboxes, the `B2B_Account_Admin`
permission set (Apex class access + FLS for the panel), `ContactTrigger`,
`CommerceUserCreationHandler`, and the order-history component that reads
`Can_View_All_Orders__c`.

`ContactAdminSyncAsync` and `FinancialAccessSyncAsync` are the `@future`
helpers the org's `ContactTrigger` calls. Both run **without sharing**: a
future runs as the user whose transaction queued it, and when that is a
storefront admin using the panel, a sharing-enforced User lookup returns
nothing and the job assigns nothing. `FinancialAccessController` is an older
standalone entry point for the financial toggle; the main panel now covers it.

The repo no longer ships a Contact trigger. The org's `ContactTrigger` already
calls these helpers; the copy that used to live here (`ContactAdminSync`) ran
the same sync a second time on every save and must be deleted from any org it
was deployed to.

## Purchasing

The Can Purchase toggle writes the per-site Places Orders checkbox on the
Contact; the sites decide from that whether a buyer can check out. This repo no
longer ships the `B2B_Purchaser` permission set, the `B2B_Can_Purchase` custom
permission, or the Order validation rule that used to gate checkout.

## Deploying

```
sf project deploy start --source-dir force-app --dry-run   # validate first
sf project deploy start --source-dir force-app
sf apex run test --tests B2BAccountAdminServiceTest --tests B2BAccountAdminControllerTest --tests B2BAuditServiceTest --result-format human --synchronous
```

After deploying, open each store's page in Experience Builder, select the
**B2B Account Users** component, and set the status field and Can Purchase
field for that site (see the table above).

Tests do not depend on how the deploying user is set up. Inside each test
(rolled back afterwards) `B2BAccountAdminTestUtils` gives the running user a
role if they have none (Salesforce requires the Account owner to have a role
before it creates a storefront User) and a test-only permission set,
`B2B_Admin_Panel_Test_Access`, with Read/Edit on the panel's Contact fields;
service tests run inside `System.runAs(B2BAccountAdminTestUtils.panelUser())`.
Required custom Contact fields the org adds (such as
`Associated_DRI_Companies__c`) are filled from the field's own picklist values.
Storefront Users are created with the external profile whose license has a
free seat and that existing storefront Users already use. If one still can't
be created, the tests that need it skip, and the debug log has a line starting
"Skipping community user creation in test" with the reason.

Tests resolve the Can Purchase slot to `Places_Orders_Caps_Direct__c` and the
status slot to `Caps_Direct_Commerce_Status__c` when those exist, and otherwise
fall back to `Can_View_All_Orders__c` and the standard `LeadSource` picklist,
so they pass either way. Tests that need a storefront User skip gracefully in
orgs without a community profile.
