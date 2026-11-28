import { LightningElement, track } from 'lwc';
import getPlanner from '@salesforce/apex/WorkPlannerController.getPlanner';

export default class WorkPlanner extends LightningElement {
    @track weekLabels = [];
    @track rows = [];
    capacity = 40;
    weekCount = '8';
    startDate;
    loading = false;
    error;
    practiceFilter = 'All';

    weekOptions = [
        { label: '4 weeks', value: '4' },
        { label: '8 weeks', value: '8' },
        { label: '12 weeks', value: '12' },
        { label: '26 weeks', value: '26' }
    ];

    connectedCallback() {
        this.startDate = this.mondayOf(new Date());
        this.load();
    }

    mondayOf(d) {
        const copy = new Date(d.getTime());
        const day = copy.getDay();
        copy.setDate(copy.getDate() + (day === 0 ? -6 : 1 - day));
        return copy.toISOString().slice(0, 10);
    }

    async load() {
        this.loading = true;
        try {
            const data = await getPlanner({
                startDateText: this.startDate,
                weekCount: parseInt(this.weekCount, 10)
            });
            this.weekLabels = data.weekLabels;
            this.capacity = data.capacity;
            this.rows = data.rows.map((r) => ({
                ...r,
                rowClass: r.hasOverAllocation ? 'row-name has-over' : 'row-name',
                subtitle: [r.role, r.region].filter((x) => x).join(' · ')
            }));
            this.error = undefined;
        } catch (e) {
            this.error =
                e && e.body && e.body.message ? e.body.message : 'Could not load the planner.';
            this.rows = [];
        } finally {
            this.loading = false;
        }
    }

    get practiceOptions() {
        const names = [...new Set(this.rows.map((r) => r.practice).filter((p) => p))];
        return [{ label: 'All practices', value: 'All' }].concat(
            names.map((n) => ({ label: n, value: n }))
        );
    }

    get visibleRows() {
        if (this.practiceFilter === 'All') return this.rows;
        return this.rows.filter((r) => r.practice === this.practiceFilter);
    }

    get hasRows() {
        return this.visibleRows.length > 0;
    }

    get overAllocatedCount() {
        return this.visibleRows.filter((r) => r.hasOverAllocation).length;
    }

    get hasOverAllocation() {
        return this.overAllocatedCount > 0;
    }

    get overAllocationMessage() {
        const n = this.overAllocatedCount;
        return n === 1
            ? '1 engineer is booked past capacity in this window.'
            : n + ' engineers are booked past capacity in this window.';
    }

    get capacityNote() {
        return 'Capacity is ' + this.capacity + ' hours a week.';
    }

    handleWeeksChange(event) {
        this.weekCount = event.detail.value;
        this.load();
    }

    handlePracticeChange(event) {
        this.practiceFilter = event.detail.value;
    }

    handleStartChange(event) {
        this.startDate = event.target.value;
        this.load();
    }

    handleShiftBack() {
        this.shiftWeeks(-parseInt(this.weekCount, 10));
    }

    handleShiftForward() {
        this.shiftWeeks(parseInt(this.weekCount, 10));
    }

    shiftWeeks(delta) {
        const d = new Date(this.startDate);
        d.setDate(d.getDate() + delta * 7);
        this.startDate = d.toISOString().slice(0, 10);
        this.load();
    }

    handleToday() {
        this.startDate = this.mondayOf(new Date());
        this.load();
    }
}