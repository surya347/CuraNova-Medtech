import { LightningElement, wire, track } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getPendingApprovals from '@salesforce/apex/TimecardApprovalController.getPendingApprovals';
import approve from '@salesforce/apex/TimecardApprovalController.approve';
import reject from '@salesforce/apex/TimecardApprovalController.reject';

/** Over this share of the week on non-billable work, the row is worth a second look. */
const NON_BILLABLE_LIMIT = 0.2;

export default class TimecardApprovals extends LightningElement {
    @track rows = [];
    selected = new Set();
    approveComment = '';
    rejectComment = '';
    rejectTarget;
    rejectTargetName;
    showRejectModal = false;
    working = false;
    error;

    wiredResult;

    @wire(getPendingApprovals)
    handleWired(result) {
        this.wiredResult = result;
        const { data, error } = result;
        if (data) {
            this.error = undefined;
            const decorated = data.map((r) => this.decorate(r));
            // Drop anything that has since left the queue, so the count stays honest.
            const live = new Set(decorated.map((r) => r.workitemId));
            this.selected = new Set([...this.selected].filter((id) => live.has(id)));
            this.rows = decorated.map((r) => ({
                ...r,
                isSelected: this.selected.has(r.workitemId)
            }));
        } else if (error) {
            this.error = this.readError(error, 'Could not load your approval queue.');
            this.rows = [];
        }
    }

    /** Everything the template needs, worked out once rather than on every re-render. */
    decorate(row) {
        const total = row.totalHours || 0;
        const billable = row.billableHours || 0;
        const nonBillable = row.nonBillableHours || 0;
        const share = total > 0 ? nonBillable / total : 0;
        const percent = Math.round(share * 100);
        const heavy = total > 0 && share > NON_BILLABLE_LIMIT;
        const margin = row.projectMarginPercent;
        const hasMargin = margin !== null && margin !== undefined;

        return {
            ...row,
            isSelected: false,
            splitLabel: billable + ' billable / ' + nonBillable + ' not',
            nonBillablePercent: percent,
            isNonBillableHeavy: heavy,
            nonBillableClass: heavy ? 'metric flagged' : 'metric',
            nonBillableNote: heavy
                ? percent + '% of the week is not billable'
                : 'Within the usual range',
            marginLabel: hasMargin ? margin + '%' : 'No margin yet',
            marginClass: hasMargin && margin < 20 ? 'metric flagged' : 'metric',
            weekLabel: this.formatWeek(row.weekStart),
            practiceLabel: row.practice || 'No practice set'
        };
    }

    formatWeek(iso) {
        if (!iso) return 'No week set';
        const d = new Date(iso + 'T00:00:00');
        return (
            'Week of ' +
            d.toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' })
        );
    }

    readError(error, fallback) {
        if (error && error.body && error.body.message) return error.body.message;
        if (error && Array.isArray(error.body) && error.body.length) {
            return error.body[0].message;
        }
        if (error && error.message) return error.message;
        return fallback;
    }

    get hasRows() {
        return this.rows.length > 0;
    }

    get nothingSelected() {
        return this.selected.size === 0 || this.working;
    }

    get allSelected() {
        return this.hasRows && this.selected.size === this.rows.length;
    }

    get approveLabel() {
        const n = this.selected.size;
        if (n === 0) return 'Approve selected';
        return n === 1 ? 'Approve 1 week' : 'Approve ' + n + ' weeks';
    }

    get queueSummary() {
        const n = this.rows.length;
        const base = n === 1 ? '1 week waiting on you' : n + ' weeks waiting on you';
        const flagged = this.rows.filter((r) => r.isNonBillableHeavy).length;
        if (flagged === 0) return base + '.';
        return base + ', ' + flagged + ' with heavy non-billable time.';
    }

    get rejectDisabled() {
        return this.working || !this.rejectComment || !this.rejectComment.trim();
    }

    handleSelectAll(event) {
        this.selected = event.target.checked
            ? new Set(this.rows.map((r) => r.workitemId))
            : new Set();
        this.applySelection();
    }

    handleRowSelect(event) {
        const id = event.target.dataset.id;
        const next = new Set(this.selected);
        if (event.target.checked) {
            next.add(id);
        } else {
            next.delete(id);
        }
        this.selected = next;
        this.applySelection();
    }

    applySelection() {
        this.rows = this.rows.map((r) => ({
            ...r,
            isSelected: this.selected.has(r.workitemId)
        }));
    }

    handleApproveComment(event) {
        this.approveComment = event.target.value;
    }

    handleRejectComment(event) {
        this.rejectComment = event.target.value;
    }

    async handleApproveSelected() {
        if (this.selected.size === 0) return;
        const count = this.selected.size;
        this.working = true;
        try {
            await approve({
                workitemIds: [...this.selected],
                comments: this.approveComment
            });
            this.toast(
                'Approved',
                count === 1 ? 'One week approved.' : count + ' weeks approved.',
                'success'
            );
            this.selected = new Set();
            this.approveComment = '';
            await this.refresh();
        } catch (e) {
            this.toast('Nothing was approved', this.readError(e, 'The approval failed.'), 'error');
        } finally {
            this.working = false;
        }
    }

    handleOpenReject(event) {
        this.rejectTarget = event.target.dataset.id;
        const row = this.rows.find((r) => r.workitemId === this.rejectTarget);
        this.rejectTargetName = row
            ? row.resourceName + ' — ' + row.weekLabel
            : 'this week';
        this.rejectComment = '';
        this.showRejectModal = true;
    }

    handleCloseReject() {
        this.showRejectModal = false;
        this.rejectTarget = undefined;
        this.rejectComment = '';
    }

    async handleConfirmReject() {
        this.working = true;
        try {
            await reject({ workitemId: this.rejectTarget, comments: this.rejectComment });
            this.toast('Sent back', 'The engineer has been told why.', 'success');
            this.showRejectModal = false;
            this.rejectTarget = undefined;
            this.rejectComment = '';
            await this.refresh();
        } catch (e) {
            this.toast('Nothing was rejected', this.readError(e, 'The rejection failed.'), 'error');
        } finally {
            this.working = false;
        }
    }

    async handleRefresh() {
        this.working = true;
        try {
            await this.refresh();
        } finally {
            this.working = false;
        }
    }

    refresh() {
        return refreshApex(this.wiredResult);
    }

    toast(title, message, variant) {
        this.dispatchEvent(
            new ShowToastEvent({
                title,
                message,
                variant,
                mode: variant === 'error' ? 'sticky' : 'dismissable'
            })
        );
    }
}