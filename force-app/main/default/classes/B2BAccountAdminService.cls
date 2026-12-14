/**
 * Business logic + DML for the B2B Account Admin panel.
 *
 * The panel works at the CONTACT level. Every permission toggle (Admin, Can
 * Purchase, See All Orders, Financial Access) flips a checkbox field on the
 * Contact record, and Invite writes the site's commerce-status picklist
 * (e.g. Caps_Direct_Commerce_Status__c = 'Approved'). The org's ContactTrigger
 * watches those fields and takes care of the User-level work: provisioning
 * the community User when the status becomes Approved, and assigning or
 * removing permission sets from the flags. This class never touches
 * PermissionSetAssignment or Buyer Group membership.
 *
 * The field API names (and the status values) are configured on the
 * b2bAccountUsers component in Experience Builder and passed in per call.
 * Every name is validated against the Contact describe before it is used: it
 * must exist, be the right type (Checkbox for flags, Picklist for the status
 * field), and be readable (and, for writes, updateable) by the running user.
 * Because the names are validated against the schema map they are safe to
 * splice into dynamic SOQL and SObject.put().
 *
 * Approval is written in its OWN DML, after the Contact exists, because the
 * ContactTrigger only provisions users on after-update transitions into
 * Approved. Add user is therefore: insert Contact -> update status -> update
 * permission flags. The flags go last so their @future permission-set sync is
 * enqueued after the @future user creation; that ordering is best-effort only
 * (futures have no guaranteed order), see the README on the admin-at-creation
 * gap.
 *
 * The only User-level operations that remain are deactivate, reactivate, and
 * password reset. Those still need the User record, so the panel reads Users
 * (read-only) to know which Contacts have one.
 *
 * Runs "without sharing" deliberately: every entry point comes from
 * B2BAccountAdminController, which already verifies the caller is an Account
 * Admin and that any target Contact/User belongs to the caller's Account.
 * Buyer users typically can read sibling Contacts on their Account but cannot
 * edit them via implicit sharing, so admin operations need to skip record-level
 * sharing and rely on the controller's gate. Object-level CRUD and FLS are
 * still enforced (see describeFlagField).
 */
public without sharing class B2BAccountAdminService {

    /**
     * The Contact field that decides whether the RUNNING user may use the
     * panel at all. This is intentionally NOT configurable from the client:
     * a caller could otherwise name any checkbox that happens to be true on
     * their own Contact and pass the gate.
     */
    public static final String ADMIN_GATE_FIELD = 'Is_Account_Admin__c';

    /**
     * Multi-select picklist (CDN / DDT) recording which DRI companies a
     * Contact belongs to. The org makes it required, so Add user must set it.
     * Resolved by describe, never referenced statically, so the class still
     * compiles in an org that does not have the field (it is then skipped).
     */
    public static final String DRI_COMPANY_FIELD = 'Associated_DRI_Companies__c';

    public static final String TOGGLE_ADMIN      = 'admin';
    public static final String TOGGLE_PURCHASE   = 'purchase';
    public static final String TOGGLE_ALL_ORDERS = 'allOrders';
    public static final String TOGGLE_FINANCIAL  = 'financial';

    public class AdminException extends Exception {}

    /** Contact field API names (and status values) configured on the component. */
    public class FieldConfig {
        public String adminField;
        public String purchaseField;
        public String allOrdersField;
        public String financialField;
        /** Per-site commerce status picklist, e.g. Caps_Direct_Commerce_Status__c. */
        public String statusField;
        /** Picklist value that means "invited" and makes the trigger provision a User. */
        public String approvedValue;
        /** Picklist value written on Cancel invite / Deactivate. Blank clears the field. */
        public String revokedValue;
        /**
         * This site's value of Associated_DRI_Companies__c (CDN or DDT). Only
         * Add user and Invite use it; every other action leaves it null.
         */
        public String driCompanyValue;

        /** Validates every field for read access and returns canonical names/values. */
        public FieldConfig validateForRead() {
            FieldConfig v = new FieldConfig();
            v.adminField     = B2BAccountAdminService.describeFlagField(adminField,     false).getName();
            v.purchaseField  = B2BAccountAdminService.describeFlagField(purchaseField,  false).getName();
            v.allOrdersField = B2BAccountAdminService.describeFlagField(allOrdersField, false).getName();
            v.financialField = B2BAccountAdminService.describeFlagField(financialField, false).getName();
            v.statusField    = B2BAccountAdminService.describeStatusField(statusField, false).getName();
            v.approvedValue  = B2BAccountAdminService.requireStatusValue(approvedValue, 'Approved status value');
            v.revokedValue   = String.isBlank(revokedValue) ? null : revokedValue.trim();
            // Validated by resolveDriCompany where it is written.
            v.driCompanyValue = String.isBlank(driCompanyValue) ? null : driCompanyValue.trim();
            return v;
        }
    }

    public class UserRow {
        @AuraEnabled public Id contactId;
        @AuraEnabled public Id userId;
        @AuraEnabled public String firstName;
        @AuraEnabled public String lastName;
        @AuraEnabled public String email;
        @AuraEnabled public Boolean hasUser;            // a community User exists (active or not)
        @AuraEnabled public Boolean isActive;           // a community User exists AND is active
        @AuraEnabled public Boolean isCurrentUser;      // this row is the running user (caller)
        @AuraEnabled public Boolean isInvited;          // status field equals the approved value
        @AuraEnabled public String commerceStatus;      // raw value of the status field
        @AuraEnabled public Datetime lastModified;
        @AuraEnabled public Boolean isAccountAdmin;
        @AuraEnabled public Boolean canPurchase;
        @AuraEnabled public Boolean canViewAllOrders;
        @AuraEnabled public Boolean hasFinancialAccess;
    }

    /** Newest-modified first; used for every row that isn't an active user. */
    public class LastModifiedDesc implements Comparator<UserRow> {
        public Integer compare(UserRow a, UserRow b) {
            if (a.lastModified == b.lastModified) return 0;
            if (a.lastModified == null) return 1;
            if (b.lastModified == null) return -1;
            return a.lastModified > b.lastModified ? -1 : 1;
        }
    }

    public class CreateContactPayload {
        public String firstName;
        public String lastName;
        public String email;
        public Boolean grantAdmin;
        public Boolean grantPurchase;
        public Boolean grantAllOrders;
        public Boolean grantFinancial;
    }

    // ---------- caller / authorization ----------

    public static Id getCallerAccountId() {
        Id contactId = [
            SELECT ContactId FROM User WHERE Id = :UserInfo.getUserId() LIMIT 1
        ].ContactId;
        if (contactId == null) {
            throw new AdminException('Running user is not linked to a Contact.');
        }
        return [SELECT AccountId FROM Contact WHERE Id = :contactId LIMIT 1].AccountId;
    }

    /**
     * Contact-level gate: the caller's Contact must have Is_Account_Admin__c
     * set. Apex class access (granted by the B2B_Account_Admin permission set,
     * which org automation assigns from the same flag) is enforced by the
     * platform before any @AuraEnabled method runs, so no separate permission
     * set check is needed here.
     */
    public static Boolean isCallerAccountAdmin() {
        Id contactId = [
            SELECT ContactId FROM User WHERE Id = :UserInfo.getUserId() LIMIT 1
        ].ContactId;
        if (contactId == null) {
            return false;
        }
        Contact c = [
            SELECT Is_Account_Admin__c FROM Contact WHERE Id = :contactId LIMIT 1
        ];
        return c.Is_Account_Admin__c == true;
    }

    public static void assertTargetOnCallerAccount(Id accountId, Id targetContactId) {
        Contact t = [
            SELECT AccountId FROM Contact WHERE Id = :targetContactId LIMIT 1
        ];
        if (t.AccountId != accountId) {
            throw new AdminException('Unauthorized: target is not on your Account.');
        }
    }

    public static void assertTargetUserOnCallerAccount(Id accountId, Id targetUserId) {
        User u = [
            SELECT ContactId FROM User WHERE Id = :targetUserId LIMIT 1
        ];
        if (u.ContactId == null) {
            throw new AdminException('Target user is not a community buyer.');
        }
        assertTargetOnCallerAccount(accountId, u.ContactId);
    }

    // ---------- read ----------

    public static List<UserRow> listAccountUsers(Id accountId, FieldConfig config) {
        FieldConfig cfg = config.validateForRead();

        // Read-only look at community Users so the panel can show status and
        // offer the remaining User-level actions (deactivate / reactivate /
        // password reset).
        Map<Id, User> usersByContact = new Map<Id, User>();
        for (User u : [
            SELECT Id, ContactId, IsActive
            FROM User
            WHERE ContactId != null
              AND Contact.AccountId = :accountId
        ]) {
            usersByContact.put(u.ContactId, u);
        }

        // Distinct configured fields (two toggles may legitimately point at
        // the same field, and SOQL rejects duplicate columns).
        Set<String> flagFields = new Set<String>{
            cfg.adminField, cfg.purchaseField, cfg.allOrdersField,
            cfg.financialField, cfg.statusField
        };
        String soql =
            'SELECT Id, FirstName, LastName, Email, LastModifiedDate, ' +
            String.join(new List<String>(flagFields), ', ') +
            ' FROM Contact WHERE AccountId = :accountId ORDER BY LastName, FirstName';

        // Active users first (by name), then everyone else — inactive users,
        // pending invites, uninvited contacts — by most recently modified.
        List<UserRow> active = new List<UserRow>();
        List<UserRow> others = new List<UserRow>();

        for (Contact c : Database.query(soql)) {
            UserRow r = new UserRow();
            r.contactId          = c.Id;
            r.firstName          = c.FirstName;
            r.lastName           = c.LastName;
            r.email              = c.Email;
            r.lastModified       = c.LastModifiedDate;
            r.isAccountAdmin     = flag(c, cfg.adminField);
            r.canPurchase        = flag(c, cfg.purchaseField);
            r.canViewAllOrders   = flag(c, cfg.allOrdersField);
            r.hasFinancialAccess = flag(c, cfg.financialField);
            r.commerceStatus     = (String) c.get(cfg.statusField);
            r.isInvited          = isApproved(c, cfg);

            User u = usersByContact.get(c.Id);
            if (u == null) {
                r.hasUser       = false;
                r.isActive      = false;
                r.isCurrentUser = false;
                others.add(r);
            } else {
                r.userId        = u.Id;
                r.hasUser       = true;
                r.isActive      = u.IsActive;
                r.isCurrentUser = (u.Id == UserInfo.getUserId());
                if (u.IsActive) {
                    active.add(r);
                } else {
                    others.add(r);
                }
            }
        }

        others.sort(new LastModifiedDesc());
        List<UserRow> ordered = new List<UserRow>();
        ordered.addAll(active);
        ordered.addAll(others);
        return ordered;
    }

    // ---------- create / invite ----------

    /**
     * Creates (or reuses) a Contact on the Account with the given name and
     * email, then approves it for the site so the ContactTrigger provisions
     * the User, then writes the chosen permission flags.
     *
     * Three separate DMLs on purpose:
     *   1. insert/update Contact (name, email)      -> the record exists
     *   2. update status = approved                 -> after-update transition
     *                                                  the trigger reacts to
     *                                                  (user creation, @future)
     *   3. update permission flags                  -> flag-driven permission
     *                                                  set sync (@future) is
     *                                                  enqueued after (2)
     */
    public static Id createContact(Id accountId, CreateContactPayload payload, FieldConfig config) {
        if (String.isBlank(payload.firstName)
            || String.isBlank(payload.lastName)
            || String.isBlank(payload.email)) {
            throw new AdminException('First name, last name, and email are required.');
        }
        // Permission sets that follow a flag (Admin, Financial) are assigned
        // by org automation that only acts on Contacts that already have a
        // User. A brand-new Contact has none yet, so granting those at
        // creation would set the flag without the permission set ever
        // arriving. Force the order instead: create the user, then grant.
        if (payload.grantAdmin == true) {
            throw new AdminException(
                'Create the user first, then set them as an admin from their row once they are Active.'
            );
        }
        if (payload.grantFinancial == true) {
            throw new AdminException(
                'Create the user first, then grant financial access from their row once they are Active.'
            );
        }

        FieldConfig cfg = config.validateForRead();
        describeFlagField(cfg.adminField,     true);
        describeFlagField(cfg.purchaseField,  true);
        describeFlagField(cfg.allOrdersField, true);
        describeFlagField(cfg.financialField, true);
        describeStatusField(cfg.statusField,  true);
        DriCompanyField dri = resolveDriCompany(cfg.driCompanyValue);

        // If a Contact with this email already exists on the Account, reuse it
        // instead of inserting a duplicate. Accounts sometimes carry several
        // Contacts with the same email; if any of them already has a User
        // the email is that person's login and nobody else can be invited
        // with it, so refuse and point at the row. Otherwise reuse the oldest.
        Contact existing;
        String existingSoql =
            'SELECT Id, ' + cfg.statusField + dri.selectSuffix() +
            ' FROM Contact WHERE AccountId = :accountId AND Email = :emailValue ORDER BY CreatedDate';
        String emailValue = payload.email;
        List<Contact> matches = Database.query(existingSoql);
        if (!matches.isEmpty()) {
            for (Contact m : matches) {
                assertNotAlreadyInvited(m, cfg);
            }
            existing = matches[0];
        }
        // Same-Account duplicates were handled above; this guards the login.
        assertEmailAvailable(accountId, payload.email, existing == null ? null : existing.Id, false);

        // (1) The Contact itself.
        Contact c = existing == null
            ? new Contact(AccountId = accountId, Email = payload.email)
            : new Contact(Id = existing.Id);
        c.FirstName = payload.firstName;
        c.LastName  = payload.lastName;
        if (existing == null) {
            dri.applyToNew(c);
        } else {
            dri.applyToExisting(existing, c);
        }
        upsert c;

        // (2) Approve for the site in its own transaction step.
        Contact approval = new Contact(Id = c.Id);
        approval.put(cfg.statusField, cfg.approvedValue);
        update approval;

        // (3) Permission flags last. A null grant means the form didn't
        // offer that toggle (hidden in Builder), so the field is left alone.
        Contact flags = new Contact(Id = c.Id);
        Boolean anyFlag = false;
        if (payload.grantAdmin     != null) { flags.put(cfg.adminField,     payload.grantAdmin);     anyFlag = true; }
        if (payload.grantPurchase  != null) { flags.put(cfg.purchaseField,  payload.grantPurchase);  anyFlag = true; }
        if (payload.grantAllOrders != null) { flags.put(cfg.allOrdersField, payload.grantAllOrders); anyFlag = true; }
        if (payload.grantFinancial != null) { flags.put(cfg.financialField, payload.grantFinancial); anyFlag = true; }
        if (anyFlag) {
            update flags;
        }

        B2BAuditService.log(
            accountId, c.Id, null,
            B2BAuditService.ACTION_CREATE_CONTACT,
            'Added ' + payload.email +
            ' | reusedContact=' + (existing != null) +
            ' admin=' + (payload.grantAdmin == true) +
            ' purchase=' + (payload.grantPurchase == true) +
            ' allOrders=' + (payload.grantAllOrders == true) +
            ' financial=' + (payload.grantFinancial == null ? 'untouched' : String.valueOf(payload.grantFinancial)) +
            ' | ' + cfg.statusField + ' set to ' + cfg.approvedValue +
            dri.auditSuffix()
        );
        return c.Id;
    }

    /** Approves an existing Contact (that has no User yet) for the site. */
    public static void inviteExistingContact(Id accountId, Id contactId, FieldConfig config) {
        FieldConfig cfg = config.validateForRead();
        describeStatusField(cfg.statusField, true);
        DriCompanyField dri = resolveDriCompanyOptional(cfg.driCompanyValue);
        List<Contact> found = Database.query(
            'SELECT Id, Email, ' + cfg.statusField + dri.selectSuffix() +
            ' FROM Contact WHERE Id = :contactId LIMIT 1'
        );
        if (found.isEmpty()) {
            throw new AdminException('Contact not found.');
        }
        Contact c = found[0];
        if (String.isBlank(c.Email)) {
            throw new AdminException('Contact has no email address — add one before inviting.');
        }
        assertNotAlreadyInvited(c, cfg);

        // The company goes on in the same DML as the approval: the Contact
        // must belong to this site's company before its user is provisioned.
        Contact approval = new Contact(Id = c.Id);
        dri.applyToExisting(c, approval);
        approval.put(cfg.statusField, cfg.approvedValue);
        update approval;

        B2BAuditService.log(
            accountId, c.Id, null,
            B2BAuditService.ACTION_INVITE_USER,
            'Invited ' + c.Email + ' | ' + cfg.statusField + ' set to ' + cfg.approvedValue +
            dri.auditSuffix()
        );
    }

    /** Un-approves a Contact whose invite has not produced a User. */
    public static void cancelInvite(Id accountId, Id contactId, FieldConfig config) {
        FieldConfig cfg = config.validateForRead();
        describeStatusField(cfg.statusField, true);
        Contact c = new Contact(Id = contactId);
        c.put(cfg.statusField, cfg.revokedValue);
        update c;
        B2BAuditService.log(
            accountId, contactId, null,
            B2BAuditService.ACTION_CANCEL_INVITE,
            'Invite cancelled | ' + cfg.statusField + ' set to ' + describeValue(cfg.revokedValue)
        );
    }

    private static void assertNotAlreadyInvited(Contact c, FieldConfig cfg) {
        List<User> users = [SELECT Id, IsActive FROM User WHERE ContactId = :c.Id LIMIT 1];
        if (!users.isEmpty()) {
            throw new AdminException(users[0].IsActive
                ? 'This Contact already has an active user. Use the row in the table to manage them.'
                : 'This Contact has a deactivated user. Use Reactivate instead of inviting again.');
        }
        if (isApproved(c, cfg)) {
            throw new AdminException(
                'This Contact has already been invited. If the invite never arrived, cancel it and invite again.'
            );
        }
    }

    // ---------- toggles ----------

    /**
     * Sets a single checkbox field on the target Contact. toggleKey is only
     * used to pick a readable audit action (see B2BAuditService).
     */
    public static void setContactFlag(Id accountId, Id targetContactId, String fieldApiName, Boolean value, String toggleKey) {
        String field = describeFlagField(fieldApiName, true).getName();
        Boolean grant = value == true;

        Contact c = new Contact(Id = targetContactId);
        c.put(field, grant);
        update c;

        B2BAuditService.log(
            accountId, targetContactId, null,
            auditActionFor(toggleKey, grant),
            field + ' set to ' + grant
        );
    }

    /**
     * Legacy entry points kept for org-side callers that predate the
     * field-driven API (B2BAdminActivityControllerTest). They write the
     * default fields; the panel itself calls setContactFlag with the
     * Builder-configured names.
     */
    public static void setAllOrdersVisibility(Id accountId, Id targetContactId, Boolean grant) {
        setContactFlag(accountId, targetContactId, 'Can_View_All_Orders__c', grant, TOGGLE_ALL_ORDERS);
    }

    public static void setAdminRole(Id accountId, Id targetContactId, Boolean grant) {
        setContactFlag(accountId, targetContactId, ADMIN_GATE_FIELD, grant, TOGGLE_ADMIN);
    }

    @TestVisible
    private static String auditActionFor(String toggleKey, Boolean grant) {
        if (toggleKey == TOGGLE_ADMIN) {
            return grant ? B2BAuditService.ACTION_GRANT_ADMIN : B2BAuditService.ACTION_REVOKE_ADMIN;
        }
        if (toggleKey == TOGGLE_PURCHASE) {
            return grant ? B2BAuditService.ACTION_GRANT_PURCHASE : B2BAuditService.ACTION_REVOKE_PURCHASE;
        }
        if (toggleKey == TOGGLE_ALL_ORDERS) {
            return grant ? B2BAuditService.ACTION_GRANT_ORDER_VISIBILITY : B2BAuditService.ACTION_REVOKE_ORDER_VISIBILITY;
        }
        if (toggleKey == TOGGLE_FINANCIAL) {
            return grant ? B2BAuditService.ACTION_GRANT_FINANCIAL : B2BAuditService.ACTION_REVOKE_FINANCIAL;
        }
        return grant ? B2BAuditService.ACTION_GRANT_FLAG : B2BAuditService.ACTION_REVOKE_FLAG;
    }

    // ---------- email ----------

    public static void setContactEmail(Id accountId, Id targetContactId, String email) {
        if (String.isBlank(email)) {
            throw new AdminException('Email is required.');
        }
        Contact c = [SELECT Id, Email FROM Contact WHERE Id = :targetContactId LIMIT 1];
        assertEmailAvailable(accountId, email, targetContactId, true);
        String oldEmail = c.Email;
        c.Email = email;
        update c;
        B2BAuditService.log(
            accountId, targetContactId, null,
            B2BAuditService.ACTION_UPDATE_EMAIL,
            'Contact email updated from ' + (String.isBlank(oldEmail) ? '(blank)' : oldEmail) +
            ' to ' + email
        );
    }

    /**
     * Rejects an email that is already in use by another Contact on this
     * Account, or that is already a storefront login anywhere in the org.
     * The org's user-creation handler uses the email as the Username, so a
     * taken Username would make the invite fail silently later.
     */
    @TestVisible
    private static void assertEmailAvailable(Id accountId, String email, Id exceptContactId, Boolean checkSameAccount) {
        String cleaned = email == null ? null : email.trim();
        if (String.isBlank(cleaned)) {
            return;
        }
        List<Contact> sameAccount = checkSameAccount != true ? new List<Contact>() : [
            SELECT Id, Name FROM Contact
            WHERE AccountId = :accountId AND Email = :cleaned AND Id != :exceptContactId
            LIMIT 1
        ];
        if (!sameAccount.isEmpty()) {
            throw new AdminException(
                cleaned + ' is already used by ' + sameAccount[0].Name +
                ' on this account. Each user needs their own email address.'
            );
        }
        List<User> logins = [
            SELECT Id, ContactId FROM User
            WHERE Username = :cleaned AND ContactId != :exceptContactId
            LIMIT 1
        ];
        if (!logins.isEmpty()) {
            throw new AdminException(
                cleaned + ' is already a storefront login. Use a different email address, ' +
                'or manage that user from their own row.'
            );
        }
    }

    // ---------- remaining User-level actions ----------

    /**
     * Un-approves the Contact for the site and deactivates the User.
     * Permission set removal is left to org automation.
     */
    public static void deactivateUser(Id accountId, Id targetUserId, FieldConfig config) {
        if (targetUserId == UserInfo.getUserId()) {
            throw new AdminException('You can\'t deactivate yourself. Have another admin do it, or contact support.');
        }
        FieldConfig cfg = config.validateForRead();
        describeStatusField(cfg.statusField, true);
        User u = [SELECT Id, ContactId FROM User WHERE Id = :targetUserId LIMIT 1];

        // Non-setup DML first (Contact), then the User flip in its own
        // transaction to avoid MIXED_DML_OPERATION.
        Contact c = new Contact(Id = u.ContactId);
        c.put(cfg.statusField, cfg.revokedValue);
        update c;
        setUserActiveAsync(targetUserId, false);

        B2BAuditService.log(
            accountId, u.ContactId, u.Id,
            B2BAuditService.ACTION_DEACTIVATE_USER,
            'User deactivated | ' + cfg.statusField + ' set to ' + describeValue(cfg.revokedValue)
        );
    }

    /**
     * Re-approves the Contact (the org's user-creation handler is idempotent,
     * so re-entering Approved is safe) and reactivates the User directly.
     */
    public static void reactivateUser(Id accountId, Id targetUserId, FieldConfig config) {
        FieldConfig cfg = config.validateForRead();
        describeStatusField(cfg.statusField, true);
        User u = [SELECT Id, ContactId FROM User WHERE Id = :targetUserId LIMIT 1];

        Contact c = new Contact(Id = u.ContactId);
        c.put(cfg.statusField, cfg.approvedValue);
        update c;
        setUserActiveAsync(targetUserId, true);

        B2BAuditService.log(
            accountId, u.ContactId, u.Id,
            B2BAuditService.ACTION_REACTIVATE_USER,
            'User reactivated | ' + cfg.statusField + ' set to ' + cfg.approvedValue
        );
    }

    @future
    public static void setUserActiveAsync(Id targetUserId, Boolean isActive) {
        update new User(Id = targetUserId, IsActive = isActive);
    }

    public static void resetUserPassword(Id accountId, Id targetUserId) {
        if (targetUserId == UserInfo.getUserId()) {
            // Salesforce blocks System.resetPassword on the running user.
            throw new AdminException(
                'You can\'t reset your own password from this panel. Use the ' +
                'storefront login page\'s "Forgot password?" link instead.'
            );
        }
        User u = [SELECT Id, ContactId FROM User WHERE Id = :targetUserId LIMIT 1];
        if (!Test.isRunningTest()) {
            System.resetPassword(targetUserId, true);
        }
        B2BAuditService.log(
            accountId, u.ContactId, targetUserId,
            B2BAuditService.ACTION_RESET_PASSWORD,
            'Password reset triggered.'
        );
    }

    // ---------- audit ----------

    public static List<Admin_Audit__c> getAuditLog(Id accountId) {
        return [
            SELECT Id, Name, Actor__c, Actor__r.Name,
                   Target_Contact__c, Target_Contact__r.Name,
                   Target_User__c, Target_User__r.Name,
                   Action__c, Details__c, CreatedDate
            FROM Admin_Audit__c
            WHERE Account__c = :accountId
            ORDER BY CreatedDate DESC
            LIMIT 100
        ];
    }

    // ---------- DRI company ----------

    /** For Add user: a value is mandatory when the field exists, because the org requires it. */
    @TestVisible
    private static DriCompanyField resolveDriCompany(String configured) {
        DriCompanyField r = resolveDriCompanyOptional(configured);
        if (r.fieldExists() && !r.hasValue()) {
            throw new AdminException(
                'The DRI company for this site is not configured on the Account Users component. ' +
                'Set it in Experience Builder before adding users.'
            );
        }
        return r;
    }

    /** For Invite: an unconfigured site leaves the Contact's companies as they are. */
    @TestVisible
    private static DriCompanyField resolveDriCompanyOptional(String configured) {
        Schema.SObjectField f = CONTACT_FIELDS.get(DRI_COMPANY_FIELD.toLowerCase());
        if (f == null) {
            return new DriCompanyField(null, null);
        }
        Schema.DescribeFieldResult d = f.getDescribe();
        if (String.isBlank(configured)) {
            return new DriCompanyField(d, null);
        }
        if (d.getType() != Schema.DisplayType.MULTIPICKLIST
            && d.getType() != Schema.DisplayType.PICKLIST) {
            throw new AdminException('Contact field "' + d.getName() + '" is not a picklist field.');
        }
        if (!d.isAccessible() || !d.isUpdateable()) {
            throw new AdminException(
                'You don\'t have permission to edit Contact field "' + d.getName() + '".'
            );
        }
        String wanted = configured.trim();
        for (Schema.PicklistEntry e : d.getPicklistValues()) {
            if (e.isActive() && e.getValue().equalsIgnoreCase(wanted)) {
                return new DriCompanyField(d, e.getValue());   // canonical casing
            }
        }
        throw new AdminException(
            'DRI company "' + wanted + '" is not an active value of Contact field "' +
            d.getName() + '". Check the Account Users component in Experience Builder.'
        );
    }

    /**
     * The site's value for Associated_DRI_Companies__c, resolved once per
     * call. A new Contact gets exactly this value. An existing Contact keeps
     * the companies it already has and gains this one if it is missing, so a
     * buyer of both stores is never removed from the other store's company.
     *
     * When the org has no such field, every method is a no-op. Built by
     * resolveDriCompany / resolveDriCompanyOptional (Apex does not allow
     * static methods on inner classes).
     */
    public class DriCompanyField {
        private Schema.DescribeFieldResult field;  // null: org has no such field
        private String value;                      // null: nothing to write

        public DriCompanyField(Schema.DescribeFieldResult field, String value) {
            this.field = field;
            this.value = value;
        }

        public Boolean fieldExists() {
            return field != null;
        }

        public Boolean hasValue() {
            return value != null;
        }

        /** ", Associated_DRI_Companies__c" when the field exists, for the caller's SELECT. */
        public String selectSuffix() {
            return field == null ? '' : ', ' + field.getName();
        }

        public void applyToNew(Contact target) {
            if (value != null) {
                target.put(field.getName(), value);
            }
        }

        /** existing must have been queried with selectSuffix(). Writes only when the value is missing. */
        public void applyToExisting(Contact existing, Contact target) {
            if (value == null) {
                return;
            }
            String current = (String) existing.get(field.getName());
            String merged = withValue(current, value, field.getType() == Schema.DisplayType.MULTIPICKLIST);
            if (merged != current) {
                target.put(field.getName(), merged);
            }
        }

        public String auditSuffix() {
            return value == null ? '' : ' | ' + field.getName() + ' includes ' + value;
        }
    }

    /**
     * Adds value to a multi-select string ("CDN;DDT") unless already present,
     * compared case-insensitively. For a single-select picklist the value
     * replaces the current one. Returns current itself when nothing changes.
     * O(n) in the number of selected values.
     */
    public static String withValue(String current, String value, Boolean multiSelect) {
        if (String.isBlank(current)) {
            return value;
        }
        if (!multiSelect) {
            return current.equalsIgnoreCase(value) ? current : value;
        }
        for (String part : current.split(';')) {
            if (part.trim().equalsIgnoreCase(value)) {
                return current;
            }
        }
        return current + ';' + value;
    }

    // ---------- field helpers ----------

    private static final Map<String, Schema.SObjectField> CONTACT_FIELDS =
        Schema.SObjectType.Contact.fields.getMap();

    /**
     * Resolves a client-supplied Contact field API name to its describe,
     * enforcing that it exists, is a Checkbox, and that the running user has
     * FLS to read it (and edit it, when forWrite). Throws AdminException
     * otherwise. Use getName() on the result for the canonical API name.
     */
    public static Schema.DescribeFieldResult describeFlagField(String apiName, Boolean forWrite) {
        if (String.isBlank(apiName)) {
            throw new AdminException('A Contact field is not configured on the Account Users component.');
        }
        Schema.SObjectField f = CONTACT_FIELDS.get(apiName.trim().toLowerCase());
        if (f == null) {
            throw new AdminException('Contact field "' + apiName + '" does not exist.');
        }
        Schema.DescribeFieldResult d = f.getDescribe();
        if (d.getType() != Schema.DisplayType.BOOLEAN) {
            throw new AdminException('Contact field "' + apiName + '" is not a checkbox field.');
        }
        if (!d.isAccessible()) {
            throw new AdminException('You don\'t have access to Contact field "' + apiName + '".');
        }
        if (forWrite && !d.isUpdateable()) {
            throw new AdminException('You don\'t have permission to edit Contact field "' + apiName + '".');
        }
        return d;
    }

    /**
     * Resolves the site's commerce-status picklist field. It must exist, be a
     * Picklist, and be readable (and, when forWrite, updateable) by the
     * running user.
     */
    public static Schema.DescribeFieldResult describeStatusField(String apiName, Boolean forWrite) {
        if (String.isBlank(apiName)) {
            throw new AdminException('The commerce status field is not configured on the Account Users component.');
        }
        Schema.SObjectField f = CONTACT_FIELDS.get(apiName.trim().toLowerCase());
        if (f == null) {
            throw new AdminException('Contact field "' + apiName + '" does not exist.');
        }
        Schema.DescribeFieldResult d = f.getDescribe();
        if (d.getType() != Schema.DisplayType.PICKLIST) {
            throw new AdminException('Contact field "' + apiName + '" is not a picklist field.');
        }
        if (!d.isAccessible()) {
            throw new AdminException('You don\'t have access to Contact field "' + apiName + '".');
        }
        if (forWrite && !d.isUpdateable()) {
            throw new AdminException('You don\'t have permission to edit Contact field "' + apiName + '".');
        }
        return d;
    }

    private static String requireStatusValue(String value, String label) {
        if (String.isBlank(value)) {
            throw new AdminException(label + ' is not configured on the Account Users component.');
        }
        return value.trim();
    }

    private static Boolean isApproved(Contact c, FieldConfig cfg) {
        String v = (String) c.get(cfg.statusField);
        return v != null && v.trim().equalsIgnoreCase(cfg.approvedValue);
    }

    private static String describeValue(String v) {
        return String.isBlank(v) ? '(blank)' : v;
    }

    private static Boolean flag(Contact c, String field) {
        Boolean v = (Boolean) c.get(field);
        return v == true;
    }
}
