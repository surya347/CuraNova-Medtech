/**
 * Controller for the Staffing Console.
 *
 * The matching logic lives here rather than in the component so the work planner
 * and any future screen get the same answer. Availability comes from
 * ResourceAvailabilityService, the same class the over-allocation guard uses --
 * so what the console shows and what the save allows can never disagree.
 */
public with sharing class StaffingConsoleController {

    public class Candidate {
        @AuraEnabled public Id contactId;
        @AuraEnabled public String name;
        @AuraEnabled public String role;
        @AuraEnabled public String region;
        @AuraEnabled public Decimal rating;
        @AuraEnabled public Decimal committedHours;
        @AuraEnabled public Decimal freeHours;
        @AuraEnabled public Decimal billRate;
        @AuraEnabled public Boolean certificationValid;
        @AuraEnabled public Boolean canTakeRequest;
    }

    @AuraEnabled(cacheable=true)
    public static List<Resource_Request__c> getOpenRequests() {
        return [
            SELECT Id, Name, Role__c, Region__c, Start_Date__c, End_Date__c,
                   Hours_Per_Week__c, Status__c, Priority__c, Min_Rating__c,
                   Required_Skill__c, Required_Skill__r.Name,
                   Project__c, Project__r.Name, Project__r.Account__r.Name
            FROM Resource_Request__c
            WHERE Status__c IN ('Open', 'Proposed')
            ORDER BY Priority__c, Start_Date__c
            LIMIT 200];
    }

    /** Reference data the console filters on. Rarely changes, so it is cached. */
    @AuraEnabled(cacheable=true)
    public static List<Skill__c> getSkills() {
        return [SELECT Id, Name, Category__c FROM Skill__c ORDER BY Category__c, Name];
    }

    @AuraEnabled(cacheable=true)
    public static List<Candidate> getCandidates(Id requestId) {
        List<Candidate> results = new List<Candidate>();
        if (requestId == null) return results;

        List<Resource_Request__c> reqs = [
            SELECT Id, Role__c, Region__c, Start_Date__c, End_Date__c,
                   Hours_Per_Week__c, Min_Rating__c, Required_Skill__c
            FROM Resource_Request__c WHERE Id = :requestId];
        if (reqs.isEmpty()) return results;
        Resource_Request__c req = reqs[0];

        Decimal minRating = (req.Min_Rating__c == null) ? 0 : req.Min_Rating__c;

        // Engineers who hold the required skill at the required standard,
        // and whose certification still runs to the end of the deployment.
        Map<Id, Decimal> ratingByResource = new Map<Id, Decimal>();
        Map<Id, Boolean> certOkByResource = new Map<Id, Boolean>();

        if (req.Required_Skill__c != null) {
            for (Resource_Skill__c rs : [
                    SELECT Contact__c, Rating__c, Certified_Until__c
                    FROM Resource_Skill__c
                    WHERE Skill__c = :req.Required_Skill__c
                      AND Rating__c >= :minRating]) {

                ratingByResource.put(rs.Contact__c, rs.Rating__c);
                Boolean certOk = (rs.Certified_Until__c == null)
                                 || (req.End_Date__c == null)
                                 || (rs.Certified_Until__c >= req.End_Date__c);
                certOkByResource.put(rs.Contact__c, certOk);
            }
            if (ratingByResource.isEmpty()) return results;
        }

        List<Contact> engineers;
        if (req.Required_Skill__c != null) {
            Set<Id> withSkill = ratingByResource.keySet();
            engineers = [SELECT Id, Name, Resource_Role__c, Region__c, Default_Bill_Rate__c
                         FROM Contact
                         WHERE Is_Resource__c = true AND Id IN :withSkill
                         ORDER BY Name];
        } else {
            engineers = [SELECT Id, Name, Resource_Role__c, Region__c, Default_Bill_Rate__c
                         FROM Contact
                         WHERE Is_Resource__c = true AND Resource_Role__c = :req.Role__c
                         ORDER BY Name];
        }
        if (engineers.isEmpty()) return results;

        Set<Id> engineerIds = (new Map<Id, Contact>(engineers)).keySet();

        // One query for everyone's existing commitments across the request window.
        Map<Id, Decimal> committed = ResourceAvailabilityService.committedHours(
            engineerIds, req.Start_Date__c, req.End_Date__c);

        Decimal capacity = ResourceAvailabilityService.weeklyCapacity();
        Decimal wanted = (req.Hours_Per_Week__c == null) ? 0 : req.Hours_Per_Week__c;

        for (Contact c : engineers) {
            Candidate cand = new Candidate();
            cand.contactId = c.Id;
            cand.name = c.Name;
            cand.role = c.Resource_Role__c;
            cand.region = c.Region__c;
            cand.billRate = c.Default_Bill_Rate__c;
            cand.rating = ratingByResource.containsKey(c.Id) ? ratingByResource.get(c.Id) : null;
            cand.certificationValid = certOkByResource.containsKey(c.Id)
                                      ? certOkByResource.get(c.Id) : true;

            Decimal booked = committed.containsKey(c.Id) ? committed.get(c.Id) : 0;
            cand.committedHours = booked;
            cand.freeHours = capacity - booked;
            cand.canTakeRequest = (booked + wanted <= capacity) && cand.certificationValid;

            results.add(cand);
        }
        return results;
    }

    /**
     * Confirms a booking. The trigger snapshots the rates and enforces capacity,
     * so this method stays short and the rules cannot be bypassed by another caller.
     */
    @AuraEnabled
    public static Id staffRequest(Id requestId, Id contactId) {
        if (requestId == null || contactId == null) {
            throw new AuraHandledException('Pick a request and an engineer first.');
        }

        List<Resource_Request__c> reqs = [
            SELECT Id, Project__c, Start_Date__c, End_Date__c, Hours_Per_Week__c
            FROM Resource_Request__c WHERE Id = :requestId];
        if (reqs.isEmpty()) throw new AuraHandledException('That request no longer exists.');
        Resource_Request__c req = reqs[0];

        Assignment__c booking = new Assignment__c(
            Project__c = req.Project__c,
            Contact__c = contactId,
            Resource_Request__c = req.Id,
            Start_Date__c = req.Start_Date__c,
            End_Date__c = req.End_Date__c,
            Hours_Per_Week__c = req.Hours_Per_Week__c,
            Status__c = 'Confirmed');

        try {
            insert booking;
            update new Resource_Request__c(Id = req.Id, Status__c = 'Staffed');
        } catch (DmlException e) {
            // Surface the guard's own wording rather than a stack trace.
            throw new AuraHandledException(e.getDmlMessage(0));
        }
        return booking.Id;
    }
}