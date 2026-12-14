/**
 * Shared fixtures for B2B Account Admin tests.
 *
 * Tests need a User linked to a Contact (a "community buyer"). We look up any
 * portal-style Profile the org has (the actual name varies by sandbox), and
 * gracefully skip setup when no such Profile exists.
 *
 * The panel's Contact field names are configured in Experience Builder, so
 * tests resolve each slot to a field that is guaranteed to exist (in this repo
 * or as a standard field) when the org doesn't have the per-site defaults
 * (Places_Orders_Caps_Direct__c / Caps_Direct_Commerce_Status__c).
 *
 * Tests grant themselves what they need instead of depending on how the
 * deploying user is set up (see "Test access" below): field-level security on
 * the panel's Contact fields through a permission set created inside the
 * test, and a role for the Account owner, which Salesforce requires before it
 * will create a storefront (community) User. All of it is rolled back with
 * the test.
 */
@IsTest
public class B2BAccountAdminTestUtils {

    public static final String PERMSET_ACCOUNT_ADMIN = 'B2B_Account_Admin';

    /** Field config for tests: defaults where the org has them, repo/standard fields otherwise. */
    public static B2BAccountAdminService.FieldConfig config() {
        B2BAccountAdminService.FieldConfig cfg = new B2BAccountAdminService.FieldConfig();
        cfg.adminField     = 'Is_Account_Admin__c';
        cfg.purchaseField  = fieldOrFallback('Places_Orders_Caps_Direct__c', 'Can_View_All_Orders__c');
        cfg.allOrdersField = 'Can_View_All_Orders__c';
        cfg.financialField = 'Is_Finance_User__c';

        // Commerce status: tests deliberately use a standard Contact picklist
        // that no org automation watches, never the real per-site approval
        // field. Writing Approved to Caps_Direct_Commerce_Status__c fires the
        // org's approval flow and user-creation handler, which fault under
        // bare test data. The panel's own logic (a picklist written in its
        // own DML, read back as invited / not invited) is exercised just the
        // same. The candidate must be readable and editable by the running
        // user: Lead Source, for example, is hidden by FLS in some orgs.
        String statusField = pickStatusField();
        List<String> values = statusField == null ? new List<String>() : activePicklistValues(statusField);
        cfg.statusField   = statusField;
        cfg.approvedValue = values.isEmpty() ? null : values[0];
        cfg.revokedValue  = null;

        // This site's DRI company: the first active value of the org's
        // Associated_DRI_Companies__c, or null in an org without the field.
        List<String> companies = activePicklistValues(B2BAccountAdminService.DRI_COMPANY_FIELD);
        cfg.driCompanyValue = companies.isEmpty() ? null : companies[0];
        return cfg;
    }

    /** First standard picklist the running user can read and write, with at least one active value. */
    public static String pickStatusField() {
        Map<String, Schema.SObjectField> fields = Schema.SObjectType.Contact.fields.getMap();
        for (String candidate : new List<String>{ 'Salutation', 'LeadSource' }) {
            Schema.SObjectField f = fields.get(candidate.toLowerCase());
            if (f == null) continue;
            Schema.DescribeFieldResult d = f.getDescribe();
            if (d.getType() == Schema.DisplayType.PICKLIST && d.isAccessible() && d.isUpdateable()
                && !activePicklistValues(candidate).isEmpty()) {
                return d.getName();
            }
        }
        return null;
    }

    public static List<String> activePicklistValues(String field) {
        List<String> out = new List<String>();
        Schema.SObjectField f = Schema.SObjectType.Contact.fields.getMap().get(field.toLowerCase());
        if (f == null) return out;
        for (Schema.PicklistEntry e : f.getDescribe().getPicklistValues()) {
            if (e.isActive()) out.add(e.getValue());
        }
        return out;
    }

    /** True when the test config resolved to a usable status picklist and value. */
    public static Boolean hasStatusConfig() {
        B2BAccountAdminService.FieldConfig cfg = config();
        return cfg.statusField != null && cfg.approvedValue != null;
    }

    /**
     * Insert for fixtures that need a duplicate on purpose. allowSave gets
     * past duplicate rules whose action is Allow (alert only); a rule whose
     * action is Block cannot be bypassed from Apex. Returns false when such a
     * rule blocks the insert, so the caller can skip: the duplicate it wanted
     * cannot exist in this org. Any other failure is thrown.
     */
    public static Boolean tryInsertAllowingDuplicates(SObject record) {
        fillRequiredFields(record);
        Database.DMLOptions dml = new Database.DMLOptions();
        dml.DuplicateRuleHeader.allowSave = true;
        dml.DuplicateRuleHeader.runAsCurrentUser = true;
        Database.SaveResult r = Database.insert(record, dml);
        if (r.isSuccess()) {
            return true;
        }
        for (Database.Error e : r.getErrors()) {
            if (e.getStatusCode() == StatusCode.DUPLICATES_DETECTED) {
                System.debug(LoggingLevel.WARN, 'Duplicate rule blocked a test fixture: ' + e.getMessage());
                return false;
            }
        }
        throw new DmlException(r.getErrors()[0].getMessage());
    }

    public static String fieldOrFallback(String preferred, String fallback) {
        Map<String, Schema.SObjectField> fields = Schema.SObjectType.Contact.fields.getMap();
        return fields.containsKey(preferred.toLowerCase()) ? preferred : fallback;
    }

    public static Boolean isApproved(Id contactId, B2BAccountAdminService.FieldConfig cfg) {
        Contact c = Database.query('SELECT ' + cfg.statusField + ' FROM Contact WHERE Id = :contactId LIMIT 1');
        String v = (String) c.get(cfg.statusField);
        return v != null && v == cfg.approvedValue;
    }

    public static void approve(Id contactId, B2BAccountAdminService.FieldConfig cfg) {
        Contact c = new Contact(Id = contactId);
        c.put(cfg.statusField, cfg.approvedValue);
        update c;
    }

    /**
     * The service checks FLS via describe before writing a configured field.
     * Tests that run in system context (no runAs) skip when the running user
     * lacks edit access to the repo's Contact fields.
     */
    public static Boolean canEditPanelFields() {
        return Schema.SObjectType.Contact.fields.Is_Account_Admin__c.isUpdateable()
            && Schema.SObjectType.Contact.fields.Can_View_All_Orders__c.isUpdateable()
            && Schema.SObjectType.Contact.fields.Is_Finance_User__c.isUpdateable()
            && hasStatusConfig();
    }

    public static Boolean flag(Id contactId, String field) {
        Contact c = Database.query('SELECT ' + field + ' FROM Contact WHERE Id = :contactId LIMIT 1');
        return (Boolean) c.get(field) == true;
    }

    private static Profile communityProfileCache;
    private static Boolean communityProfileResolved = false;

    /**
     * The external profile most likely to accept a new User in this org:
     * among storefront profiles whose license has a free seat, the one most
     * active storefront Users already have (it is known to work here), then
     * any with a free seat, then any at all. Cached for the transaction.
     */
    public static Profile findCommunityProfile() {
        if (communityProfileResolved) {
            return communityProfileCache;
        }
        communityProfileResolved = true;

        List<Profile> candidates = [
            SELECT Id, Name, UserType, UserLicenseId FROM Profile
            WHERE UserType IN ('CspLitePortal','PowerCustomerSuccess','PowerPartner','CustomerSuccess')
            ORDER BY Name
        ];
        if (candidates.isEmpty()) {
            return null;
        }

        Set<Id> licensesWithSeats = new Set<Id>();
        for (UserLicense l : [SELECT Id, TotalLicenses, UsedLicenses FROM UserLicense]) {
            if (l.TotalLicenses > l.UsedLicenses) {
                licensesWithSeats.add(l.Id);
            }
        }
        Map<Id, Integer> activeUsersByProfile = new Map<Id, Integer>();
        for (AggregateResult r : [
            SELECT ProfileId pid, COUNT(Id) n FROM User
            WHERE IsActive = true AND ContactId != null
            GROUP BY ProfileId
        ]) {
            activeUsersByProfile.put((Id) r.get('pid'), (Integer) r.get('n'));
        }

        Profile best;
        Integer bestScore = -1;
        for (Profile p : candidates) {
            Integer score = 0;
            if (licensesWithSeats.contains(p.UserLicenseId)) {
                score += 1000000;
            }
            if (activeUsersByProfile.containsKey(p.Id)) {
                score += Math.min(activeUsersByProfile.get(p.Id), 999999);
            }
            if (score > bestScore) {
                best = p;
                bestScore = score;
            }
        }
        communityProfileCache = best;
        return best;
    }

    // ---------- test access ----------

    /** API name of the permission set the tests create for themselves. */
    public static final String PANEL_TEST_PERMSET = 'B2B_Admin_Panel_Test_Access';

    /**
     * Contact fields the panel reads and writes in tests. Fields the org does
     * not have, and fields FLS does not apply to (required or formula fields,
     * Salutation), are skipped when the permission set is built.
     */
    private static final List<String> PANEL_TEST_FIELDS = new List<String>{
        'Is_Account_Admin__c', 'Can_View_All_Orders__c', 'Is_Finance_User__c',
        'Places_Orders_Caps_Direct__c', 'Caps_Direct_Commerce_Status__c',
        'LeadSource', 'Salutation', B2BAccountAdminService.DRI_COMPANY_FIELD
    };

    private static Id panelUserId;
    private static Id panelPermSetId;

    /**
     * The user to run panel tests as: the user running the tests, after
     * giving them (inside the test only, rolled back afterwards) a role and
     * the test permission set. Use it as System.runAs(panelUser()) { ... }:
     * field access granted during a test applies inside a runAs block.
     *
     * Reusing the running user consumes no extra Salesforce license seat.
     * If the role or the permission set cannot be created, the tests run
     * with whatever access the user already has and skip as before.
     */
    public static User panelUser() {
        if (panelUserId == null) {
            panelUserId = UserInfo.getUserId();
            System.runAs(new User(Id = panelUserId)) {
                ensureRole(panelUserId);
                grantPanelFieldAccess(panelUserId);
            }
        }
        return new User(Id = panelUserId);
    }

    /**
     * A storefront User can only be created on an Account whose owner has a
     * role. Gives the user a test role if they have none.
     */
    private static void ensureRole(Id userId) {
        User u = [SELECT Id, UserRoleId FROM User WHERE Id = :userId LIMIT 1];
        if (u.UserRoleId != null) {
            return;
        }
        try {
            UserRole role = new UserRole(
                Name = 'B2B Panel Test Owner',
                DeveloperName = 'B2B_Panel_Test_Owner_' + String.valueOf(Crypto.getRandomInteger()).replace('-', 'n')
            );
            insert role;
            update new User(Id = userId, UserRoleId = role.Id);
        } catch (DmlException e) {
            System.debug(LoggingLevel.WARN, 'Could not give the test user a role: ' + e.getMessage());
        }
    }

    /**
     * Assigns the test permission set (Read on Account, Read/Edit on Contact,
     * Read/Edit on the panel's Contact fields) to the user, creating it on
     * first use. Failures are logged, not thrown: a storefront license may
     * not allow every permission, and those tests then skip as before.
     * Must run inside System.runAs (setup-object DML).
     */
    public static void grantPanelFieldAccess(Id userId) {
        try {
            if (panelPermSetId == null) {
                PermissionSet ps = new PermissionSet(
                    Name = PANEL_TEST_PERMSET,
                    Label = 'B2B Admin Panel Test Access'
                );
                insert ps;
                panelPermSetId = ps.Id;
                logFailures('object permission', Database.insert(new List<ObjectPermissions>{
                    new ObjectPermissions(ParentId = ps.Id, SobjectType = 'Account', PermissionsRead = true),
                    new ObjectPermissions(ParentId = ps.Id, SobjectType = 'Contact',
                        PermissionsRead = true, PermissionsEdit = true)
                }, false));
                Map<String, Schema.SObjectField> fields = Schema.SObjectType.Contact.fields.getMap();
                List<FieldPermissions> fps = new List<FieldPermissions>();
                for (String name : PANEL_TEST_FIELDS) {
                    Schema.SObjectField f = fields.get(name.toLowerCase());
                    if (f == null) continue;
                    Schema.DescribeFieldResult d = f.getDescribe();
                    if (!d.isPermissionable() || d.isCalculated()) continue;
                    fps.add(new FieldPermissions(
                        ParentId = ps.Id, SobjectType = 'Contact', Field = 'Contact.' + d.getName(),
                        PermissionsRead = true, PermissionsEdit = true
                    ));
                }
                logFailures('field permission', Database.insert(fps, false));
            }
            logFailures('permission set assignment', Database.insert(
                new List<PermissionSetAssignment>{
                    new PermissionSetAssignment(AssigneeId = userId, PermissionSetId = panelPermSetId)
                }, false));
        } catch (DmlException e) {
            System.debug(LoggingLevel.WARN, 'Could not grant test field access: ' + e.getMessage());
        }
    }

    private static void logFailures(String what, List<Database.SaveResult> results) {
        for (Database.SaveResult r : results) {
            if (!r.isSuccess()) {
                System.debug(LoggingLevel.WARN,
                    'Test ' + what + ' not created: ' + r.getErrors()[0].getMessage());
            }
        }
    }

    public static Account newAccount(String name) {
        // The owner (the running user) needs a role for storefront Users to
        // be created on this Account.
        panelUser();
        Account a = new Account(Name = name);
        fillRequiredFields(a);
        insert a;
        return a;
    }

    public static Contact newContact(Id accountId, String firstName, String lastName, Boolean isAdmin) {
        Contact c = new Contact(
            AccountId = accountId,
            FirstName = firstName,
            LastName  = lastName,
            Email     = (firstName + '.' + lastName + '@example.invalid').toLowerCase(),
            Is_Account_Admin__c = isAdmin
        );
        return insertContact(c);
    }

    /** Inserts a Contact after filling any custom fields the org marks as required. */
    public static Contact insertContact(Contact c) {
        fillRequiredFields(c);
        insert c;
        return c;
    }

    /*
     * Org-required custom fields.
     *
     * The target org can make custom fields required at the field level
     * (for example Contact.Associated_DRI_Companies__c) that this repo does not
     * own. Field-level required fields are enforced on every DML, including
     * DML in tests, so fixtures that only set the panel's own fields fail with
     * REQUIRED_FIELD_MISSING. Rather than hard-coding a field name that only
     * exists in one org (which would not compile in an org without it), the
     * fixtures discover required custom fields by describe and fill each empty
     * one with a valid sample value for its type.
     *
     * Required fields per object are cached for the transaction: the describe
     * scan is O(F) over the object's fields once, then O(R) per record for the
     * R required fields.
     */
    private static Map<Schema.SObjectType, List<Schema.DescribeFieldResult>> requiredFieldCache =
        new Map<Schema.SObjectType, List<Schema.DescribeFieldResult>>();

    /** Custom fields that must have a value on insert and that the database will not default. */
    public static List<Schema.DescribeFieldResult> requiredCustomFields(Schema.SObjectType objectType) {
        List<Schema.DescribeFieldResult> cached = requiredFieldCache.get(objectType);
        if (cached != null) {
            return cached;
        }
        List<Schema.DescribeFieldResult> required = new List<Schema.DescribeFieldResult>();
        for (Schema.SObjectField f : objectType.getDescribe().fields.getMap().values()) {
            Schema.DescribeFieldResult d = f.getDescribe();
            if (d.isCustom() && !d.isNillable() && !d.isDefaultedOnCreate()
                && !d.isCalculated() && !d.isAutoNumber()) {
                required.add(d);
            }
        }
        requiredFieldCache.put(objectType, required);
        return required;
    }

    /**
     * Fills every empty required custom field on the record with a sample
     * value. Fields the caller already set are left alone. A field whose type
     * has no safe generic value (a lookup to an object other than Account or
     * User, for example) is left empty, so the insert fails with the org's
     * own REQUIRED_FIELD_MISSING message naming the field.
     */
    public static void fillRequiredFields(SObject record) {
        if (record == null) {
            return;
        }
        for (Schema.DescribeFieldResult d : requiredCustomFields(record.getSObjectType())) {
            if (record.get(d.getName()) != null) {
                continue;
            }
            Object value = sampleValue(d);
            if (value != null) {
                record.put(d.getName(), value);
            }
        }
    }

    /** Stops a required Account-to-Account lookup from building fixtures forever. */
    private static Boolean buildingAccountFixture = false;

    private static Object sampleValue(Schema.DescribeFieldResult d) {
        switch on d.getType() {
            when PICKLIST, MULTIPICKLIST {
                for (Schema.PicklistEntry e : d.getPicklistValues()) {
                    if (e.isActive()) {
                        return e.getValue();
                    }
                }
                return null;
            }
            when STRING, TEXTAREA, PHONE, ENCRYPTEDSTRING {
                Integer maxLength = d.getLength();
                return maxLength > 0 ? 'Test'.left(maxLength) : 'Test';
            }
            when EMAIL {
                return 'required.field@example.invalid';
            }
            when URL {
                return 'https://example.invalid';
            }
            when BOOLEAN {
                return false;
            }
            when INTEGER {
                return 0;
            }
            when DOUBLE, CURRENCY, PERCENT {
                return 0.0;
            }
            when DATE {
                return Date.today();
            }
            when DATETIME {
                return System.now();
            }
            when TIME {
                return Time.newInstance(0, 0, 0, 0);
            }
            when REFERENCE {
                for (Schema.SObjectType target : d.getReferenceTo()) {
                    if (target == User.SObjectType) {
                        return UserInfo.getUserId();
                    }
                    if (target == Account.SObjectType && !buildingAccountFixture) {
                        buildingAccountFixture = true;
                        Account fixture = new Account(Name = 'Required Field Fixture');
                        fillRequiredFields(fixture);
                        try {
                            insert fixture;
                        } finally {
                            buildingAccountFixture = false;
                        }
                        return fixture.Id;
                    }
                }
                return null;
            }
            when else {
                return null;
            }
        }
    }

    /**
     * Returns a User linked to the given contact, or null when the org isn't
     * configured to let Apex create community users (no community profile,
     * or the "Allow using standard external profiles for self-registration,
     * user creation and login" Digital Experiences setting is off).
     * Callers should skip the rest of the test when this returns null so the
     * suite stays portable across orgs.
     */
    public static User newCommunityUser(Id contactId, String uniqSuffix) {
        Profile p = findCommunityProfile();
        if (p == null) {
            return null;
        }
        Contact c = [SELECT FirstName, LastName, Email FROM Contact WHERE Id = :contactId LIMIT 1];
        User u = new User(
            ContactId         = contactId,
            ProfileId         = p.Id,
            FirstName         = c.FirstName,
            LastName          = c.LastName,
            Email             = c.Email,
            Username          = c.Email + '.' + uniqSuffix + '.b2btest',
            Alias             = (c.FirstName == null ? 't' : c.FirstName.left(1)) + c.LastName.left(4),
            CommunityNickname = 'nick' + uniqSuffix,
            TimeZoneSidKey    = 'America/Los_Angeles',
            LocaleSidKey      = 'en_US',
            EmailEncodingKey  = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            IsActive          = true
        );
        // User is a setup object: insert it in its own runAs block so it
        // never collides with the caller's Contact DML (MIXED_DML_OPERATION).
        Boolean created = false;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            try {
                insert u;
                created = true;
                grantPanelFieldAccess(u.Id);
            } catch (DmlException e) {
                // Common causes: the org hasn't enabled "Allow using standard
                // external profiles for self-registration, user creation and
                // login" (Digital Experiences > Settings), or the profile's
                // license has no free seat. Treat as a soft skip so tests
                // pass regardless of org config; the reason is in the log.
                System.debug(LoggingLevel.ERROR,
                    'Skipping community user creation in test (profile ' + p.Name + '): ' + e.getMessage());
            }
        }
        return created ? u : null;
    }

    public static void assignPermSet(Id userId, String apiName) {
        List<PermissionSet> sets = [SELECT Id FROM PermissionSet WHERE Name = :apiName LIMIT 1];
        if (sets.isEmpty()) return;
        insert new PermissionSetAssignment(
            AssigneeId = userId, PermissionSetId = sets[0].Id
        );
    }
}
