import { LightningElement, wire, track } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getOpenRequests from '@salesforce/apex/StaffingConsoleController.getOpenRequests';
import getCandidates from '@salesforce/apex/StaffingConsoleController.getCandidates';
import staffRequest from '@salesforce/apex/StaffingConsoleController.staffRequest';

export default class StaffingConsole extends LightningElement {
    @track requests = [];
    @track candidates = [];
    selectedRequestId;
    @track selectedRequest;
    searchTerm = '';
    loadingCandidates = false;
    staffingId;
    error;
    wiredRequestsResult;

    @wire(getOpenRequests)
    wiredRequests(result) {
        this.wiredRequestsResult = result;
        const { data, error } = result;
        if (data) {
            this.requests = data.map((r) => this.decorateRequest(r));
            this.error = undefined;
        } else if (error) {
            this.error = this.readError(error);
        }
    }

    decorateRequest(r) {
        const selected = r.Id === this.selectedRequestId;
        const priority = r.Priority__c || 'Medium';
        return {
            ...r,
            projectName: r.Project__r ? r.Project__r.Name : 'Unassigned project',
            accountName:
                r.Project__r && r.Project__r.Account__r ? r.Project__r.Account__r.Name : '',
            skillName: r.Required_Skill__r ? r.Required_Skill__r.Name : 'Any skill',
            selected,
            cardClass: selected ? 'req-card is-selected' : 'req-card',
            priorityClass: 'pill pill-' + priority.toLowerCase(),
            ratingLabel: r.Min_Rating__c ? 'min ' + r.Min_Rating__c + '/5' : 'any rating'
        };
    }

    get hasRequests() {
        return this.requests.length > 0;
    }

    get requestCountLabel() {
        const n = this.requests.length;
        return n === 1 ? '1 open request' : n + ' open requests';
    }

    get visibleCandidates() {
        if (!this.searchTerm) return this.candidates;
        const q = this.searchTerm.toLowerCase();
        return this.candidates.filter(
            (c) =>
                (c.name && c.name.toLowerCase().includes(q)) ||
                (c.role && c.role.toLowerCase().includes(q))
        );
    }

    get hasVisibleCandidates() {
        return this.visibleCandidates.length > 0;
    }

    get availableCount() {
        return this.candidates.filter((c) => c.canTakeRequest).length;
    }

    get candidateSummary() {
        const total = this.candidates.length;
        if (total === 0) return '';
        return this.availableCount + ' of ' + total + ' can take it';
    }

    get showCandidatePanel() {
        return !!this.selectedRequestId;
    }

    get emptyCandidateHeading() {
        return this.searchTerm ? 'No match for that search' : 'Nobody matches this request';
    }

    get emptyCandidateBody() {
        if (this.searchTerm) {
            return 'Try a different name or role, or clear the search box.';
        }
        return 'No engineer holds the required skill at that standard. Lower the minimum rating on the request, or widen the role.';
    }

    async handleSelectRequest(event) {
        const requestId = event.currentTarget.dataset.id;
        this.selectedRequestId = requestId;
        this.requests = this.requests.map((r) => this.decorateRequest(r));
        this.selectedRequest = this.requests.find((r) => r.Id === requestId);
        this.searchTerm = '';
        await this.loadCandidates();
    }

    handleClearSelection() {
        this.selectedRequestId = undefined;
        this.selectedRequest = undefined;
        this.candidates = [];
        this.searchTerm = '';
        this.requests = this.requests.map((r) => this.decorateRequest(r));
    }

    handleSearch(event) {
        this.searchTerm = event.target.value;
    }

    async loadCandidates() {
        if (!this.selectedRequestId) return;
        this.loadingCandidates = true;
        try {
            const rows = await getCandidates({ requestId: this.selectedRequestId });
            this.candidates = rows.map((c) => this.decorateCandidate(c));
            this.error = undefined;
        } catch (e) {
            this.error = this.readError(e);
            this.candidates = [];
        } finally {
            this.loadingCandidates = false;
        }
    }

    decorateCandidate(c) {
        const capacity = (c.committedHours || 0) + (c.freeHours || 0) || 40;
        const usedPct = Math.min(100, Math.round(((c.committedHours || 0) / capacity) * 100));

        let statusLabel = 'Available';
        let statusClass = 'pill pill-ok';
        let reason = '';

        if (!c.certificationValid) {
            statusLabel = 'Certification lapses';
            statusClass = 'pill pill-warn';
            reason = 'Their certification expires before this deployment ends.';
        } else if (!c.canTakeRequest) {
            statusLabel = 'No capacity';
            statusClass = 'pill pill-block';
            reason = 'Already booked ' + c.committedHours + ' h/wk across these dates.';
        }

        let barClass = 'bar-fill';
        if (usedPct >= 100) barClass += ' bar-full';
        else if (usedPct >= 75) barClass += ' bar-high';

        return {
            ...c,
            initials: this.initials(c.name),
            usedPct,
            barStyle: 'width:' + usedPct + '%',
            barClass,
            statusLabel,
            statusClass,
            reason,
            hasReason: reason !== '',
            disabled: !c.canTakeRequest || this.staffingId === c.contactId,
            tileClass: c.canTakeRequest ? 'cand-card' : 'cand-card is-blocked',
            ratingLabel: c.rating ? c.rating + ' / 5' : 'not rated',
            busyLabel: (c.committedHours || 0) + ' of ' + capacity + ' h/wk booked'
        };
    }

    initials(name) {
        if (!name) return '?';
        return name
            .split(' ')
            .filter((p) => p)
            .slice(0, 2)
            .map((p) => p.charAt(0).toUpperCase())
            .join('');
    }

    async handleStaff(event) {
        const contactId = event.currentTarget.dataset.id;
        const who = this.candidates.find((c) => c.contactId === contactId);
        this.staffingId = contactId;
        this.candidates = this.candidates.map((c) => this.decorateCandidate(c));

        try {
            await staffRequest({ requestId: this.selectedRequestId, contactId });
            this.toast(
                'Booked',
                (who ? who.name : 'The engineer') + ' is now staffed on this deployment.',
                'success'
            );
            this.handleClearSelection();
            await refreshApex(this.wiredRequestsResult);
        } catch (e) {
            this.toast('Could not book this engineer', this.readError(e), 'error');
        } finally {
            this.staffingId = undefined;
            this.candidates = this.candidates.map((c) => this.decorateCandidate(c));
        }
    }

    readError(e) {
        if (!e) return 'Something went wrong.';
        if (e.body && e.body.message) return e.body.message;
        if (e.message) return e.message;
        return 'Something went wrong.';
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode: 'dismissable' }));
    }
}