import { LightningElement, wire, track } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getMyWeek from '@salesforce/apex/TimesheetController.getMyWeek';
import saveWeek from '@salesforce/apex/TimesheetController.saveWeek';
import submitWeek from '@salesforce/apex/TimesheetController.submitWeek';

const MONTHS = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];

/** 1 January 1900 was a Monday, which pins the week without asking the locale. */
const MONDAY_ANCHOR = Date.UTC(1900, 0, 1);
const DAY_MS = 86400000;

function isoOf(ms) {
    const d = new Date(ms);
    const m = String(d.getUTCMonth() + 1).padStart(2, '0');
    const day = String(d.getUTCDate()).padStart(2, '0');
    return d.getUTCFullYear() + '-' + m + '-' + day;
}

function mondayOf(iso) {
    const d = Date.parse(iso + 'T00:00:00Z');
    const offset = Math.floor((d - MONDAY_ANCHOR) / DAY_MS) % 7;
    return isoOf(d - offset * DAY_MS);
}

function todayIso() {
    const n = new Date();
    return isoOf(Date.UTC(n.getFullYear(), n.getMonth(), n.getDate()));
}

function shift(iso, days) {
    return isoOf(Date.parse(iso + 'T00:00:00Z') + days * DAY_MS);
}

function pretty(iso) {
    const d = new Date(Date.parse(iso + 'T00:00:00Z'));
    return d.getUTCDate() + ' ' + MONTHS[d.getUTCMonth()] + ' ' + d.getUTCFullYear();
}

/** Trailing zeros on an hours total read as noise: 7.5 stays 7.5, 8.00 becomes 8. */
function tidy(n) {
    const v = Math.round((Number(n) || 0) * 100) / 100;
    return String(v);
}

export default class Timesheet extends LightningElement {
    weekStartText = mondayOf(todayIso());

    @track model;
    wiredWeek;
    error;
    working = false;
    dirty = false;
    showZeroConfirm = false;

    @wire(getMyWeek, { weekStartText: '$weekStartText' })
    handleWeek(result) {
        this.wiredWeek = result;
        const { data, error } = result;
        if (data) {
            this.error = undefined;
            // An unsaved edit must never be wiped by a background refresh of the
            // same week; the engineer would lose a morning's typing to a re-render.
            if (!this.dirty) this.model = this.buildModel(data);
        } else if (error) {
            this.error = this.readError(error, 'Your week could not be loaded.');
            this.model = undefined;
        }
    }

    /* ------------------------------------------------------------- *
     * Model
     * ------------------------------------------------------------- */

    buildModel(data) {
        const model = {
            weekStartText: data.weekStartText,
            weekLabel: data.weekLabel,
            resourceName: data.resourceName,
            days: data.days.map((d) => ({
                ...d,
                headClass: d.isWeekend ? 'day weekend' : 'day'
            })),
            projects: data.projects.map((p) => this.buildProject(p))
        };
        this.recompute(model);
        return model;
    }

    buildProject(p) {
        return {
            projectId: p.projectId,
            projectName: p.projectName,
            practice: p.practice,
            timecardId: p.timecardId,
            status: p.status,
            editable: p.editable,
            readOnly: !p.editable,
            lockNote: p.lockNote,
            rejectionNote: p.rejectionNote,
            isRejected: p.status === 'Rejected',
            badgeClass: 'badge badge-' + p.status.toLowerCase().replace(/[^a-z]+/g, '-'),
            cardClass: p.editable ? 'project' : 'project locked',
            hasRows: p.rows.length > 0,
            rows: p.rows.map((r) => ({
                assignmentId: r.assignmentId,
                label: r.label,
                subtitle: r.active ? r.subtitle : r.subtitle + ' (booking closed)',
                billable: r.billable,
                notes: r.notes,
                hasNote: !!r.notes,
                showNote: false,
                noteKey: r.assignmentId + '-note',
                noteIconVariant: r.notes ? 'brand' : 'border-filled',
                days: r.days.map((d) => ({
                    key: d.key,
                    dateText: d.dateText,
                    hours: d.hours === null || d.hours === undefined ? null : d.hours,
                    entryId: d.entryId
                })),
                rowTotalLabel: '0'
            })),
            dayTotals: [],
            projectTotalLabel: '0'
        };
    }

    /** Totals are worked out in one pass so the footers move as the user types. */
    recompute(model) {
        let grand = 0;
        model.projects.forEach((p) => {
            const columns = new Array(model.days.length).fill(0);
            let projectTotal = 0;

            p.rows.forEach((row) => {
                let rowTotal = 0;
                row.days.forEach((cell, i) => {
                    const v = Number(cell.hours) || 0;
                    rowTotal += v;
                    columns[i] += v;
                });
                row.rowTotalLabel = tidy(rowTotal);
                projectTotal += rowTotal;
            });

            p.dayTotals = columns.map((v, i) => ({
                key: p.projectId + '-tot-' + i,
                label: tidy(v),
                cellClass: model.days[i].isWeekend ? 'num weekend' : 'num'
            }));
            p.projectTotalLabel = tidy(projectTotal);
            p.projectTotal = projectTotal;
            grand += projectTotal;
        });
        model.grandTotal = grand;
        model.grandTotalLabel = tidy(grand);
    }

    /* ------------------------------------------------------------- *
     * Getters
     * ------------------------------------------------------------- */

    get hasModel() {
        return !!this.model;
    }

    get projects() {
        return this.model ? this.model.projects : [];
    }

    get hasProjects() {
        return this.projects.length > 0;
    }

    get days() {
        return this.model ? this.model.days : [];
    }

    get weekLabel() {
        return this.model ? this.model.weekLabel : pretty(this.weekStartText);
    }

    get grandTotalLabel() {
        return this.model ? this.model.grandTotalLabel : '0';
    }

    get subtitle() {
        if (!this.model) return 'Your hours, week by week.';
        return this.model.resourceName + ' — ' + this.weekLabel;
    }

    get anyEditable() {
        return this.projects.some((p) => p.editable);
    }

    get saveDisabled() {
        return this.working || !this.dirty || !this.anyEditable;
    }

    get submitDisabled() {
        return this.working || this.dirty || !this.anyEditable;
    }

    get submitHelp() {
        if (!this.anyEditable) {
            return 'Every project this week has already been submitted or approved.';
        }
        if (this.dirty) {
            return 'Save your changes first, so your delivery manager sees the hours you'
                + ' actually typed rather than the last saved version.';
        }
        return 'Sends one approval request per project, each to that project’s'
            + ' delivery manager.';
    }

    get dirtyNote() {
        return this.dirty ? 'Unsaved changes' : 'All changes saved';
    }

    get dirtyClass() {
        return this.dirty ? 'state-pill unsaved' : 'state-pill';
    }

    get isThisWeek() {
        return this.weekStartText === mondayOf(todayIso());
    }

    /* ------------------------------------------------------------- *
     * Week navigation
     * ------------------------------------------------------------- */

    handlePrevious() {
        this.moveTo(shift(this.weekStartText, -7));
    }

    handleNext() {
        this.moveTo(shift(this.weekStartText, 7));
    }

    handleThisWeek() {
        this.moveTo(mondayOf(todayIso()));
    }

    handleDatePick(event) {
        const picked = event.target.value;
        if (picked) this.moveTo(mondayOf(picked));
    }

    moveTo(iso) {
        if (iso === this.weekStartText) return;
        if (this.dirty) {
            this.toast(
                'Unsaved hours',
                'Save or discard this week before moving to another one.',
                'warning'
            );
            return;
        }
        this.weekStartText = iso;
    }

    handleDiscard() {
        this.dirty = false;
        if (this.wiredWeek && this.wiredWeek.data) {
            this.model = this.buildModel(this.wiredWeek.data);
        }
        this.refresh();
    }

    /* ------------------------------------------------------------- *
     * Grid editing
     * ------------------------------------------------------------- */

    handleHoursChange(event) {
        const { project, row, day } = event.target.dataset;
        const raw = event.target.value;
        const parsed = raw === '' || raw === null ? null : Number(raw);
        const cell = this.findCell(project, row, Number(day));
        if (!cell) return;
        cell.hours = Number.isFinite(parsed) ? parsed : null;
        this.dirty = true;
        this.recompute(this.model);
        this.model = { ...this.model };
    }

    handleBillableChange(event) {
        const { project, row } = event.target.dataset;
        const target = this.findRow(project, row);
        if (!target) return;
        target.billable = event.target.checked;
        this.dirty = true;
        this.model = { ...this.model };
    }

    handleToggleNote(event) {
        const { project, row } = event.target.dataset;
        const target = this.findRow(project, row);
        if (!target) return;
        target.showNote = !target.showNote;
        this.model = { ...this.model };
    }

    handleNoteChange(event) {
        const { project, row } = event.target.dataset;
        const target = this.findRow(project, row);
        if (!target) return;
        target.notes = event.target.value;
        target.hasNote = !!event.target.value;
        target.noteIconVariant = target.hasNote ? 'brand' : 'border-filled';
        this.dirty = true;
        this.model = { ...this.model };
    }

    findProject(projectId) {
        return this.model
            ? this.model.projects.find((p) => p.projectId === projectId)
            : undefined;
    }

    findRow(projectId, assignmentId) {
        const p = this.findProject(projectId);
        return p ? p.rows.find((r) => r.assignmentId === assignmentId) : undefined;
    }

    findCell(projectId, assignmentId, index) {
        const row = this.findRow(projectId, assignmentId);
        return row ? row.days[index] : undefined;
    }

    /* ------------------------------------------------------------- *
     * Save and submit
     * ------------------------------------------------------------- */

    buildPayload() {
        return {
            projects: this.projects
                .filter((p) => p.editable)
                .map((p) => ({
                    projectId: p.projectId,
                    timecardId: p.timecardId,
                    rows: p.rows.map((r) => ({
                        assignmentId: r.assignmentId,
                        billable: r.billable,
                        notes: r.notes,
                        cells: r.days.map((d) => ({
                            entryId: d.entryId,
                            dateText: d.dateText,
                            hours: d.hours === null || d.hours === '' ? 0 : Number(d.hours)
                        }))
                    }))
                }))
        };
    }

    async handleSave() {
        await this.doSave(true);
    }

    async doSave(announce) {
        this.working = true;
        try {
            const fresh = await saveWeek({
                weekStartText: this.weekStartText,
                payloadJson: JSON.stringify(this.buildPayload())
            });
            this.dirty = false;
            this.model = this.buildModel(fresh);
            this.error = undefined;
            await this.refresh();
            if (announce) {
                this.toast(
                    'Week saved',
                    this.model.grandTotalLabel + ' hours saved as draft.',
                    'success'
                );
            }
            return true;
        } catch (e) {
            this.toast('Nothing was saved', this.readError(e, 'The save failed.'), 'error');
            return false;
        } finally {
            this.working = false;
        }
    }

    handleSubmitClick() {
        if (this.model && Number(this.model.grandTotal) === 0) {
            this.showZeroConfirm = true;
            return;
        }
        this.doSubmit();
    }

    handleCancelZero() {
        this.showZeroConfirm = false;
    }

    handleConfirmZero() {
        this.showZeroConfirm = false;
        this.doSubmit();
    }

    async doSubmit() {
        this.working = true;
        try {
            const results = await submitWeek({ weekStartText: this.weekStartText });
            const sent = results.filter((r) => r.queued);
            const stuck = results.filter((r) => !r.queued);

            if (stuck.length === 0) {
                this.toast(
                    'Sent for approval',
                    sent.length === 1
                        ? sent[0].projectName + ' is with your delivery manager.'
                        : sent.length + ' projects are with their delivery managers.',
                    'success'
                );
            } else if (sent.length === 0) {
                this.toast(
                    'Nothing went for approval',
                    stuck[0].projectName + ': ' + stuck[0].message,
                    'error'
                );
            } else {
                this.toast(
                    'Partly sent',
                    sent.length + ' of ' + results.length + ' projects went through. '
                        + stuck[0].projectName + ': ' + stuck[0].message,
                    'warning'
                );
            }
            this.dirty = false;
            await this.refresh();
        } catch (e) {
            this.toast(
                'Nothing was submitted',
                this.readError(e, 'The submission failed.'),
                'error'
            );
        } finally {
            this.working = false;
        }
    }

    async handleRefresh() {
        if (this.dirty) {
            this.toast(
                'Unsaved hours',
                'Save or discard your changes before reloading the week.',
                'warning'
            );
            return;
        }
        this.working = true;
        try {
            await this.refresh();
        } finally {
            this.working = false;
        }
    }

    async refresh() {
        const result = await refreshApex(this.wiredWeek);
        if (!this.dirty && this.wiredWeek && this.wiredWeek.data) {
            this.model = this.buildModel(this.wiredWeek.data);
        }
        return result;
    }

    /* ------------------------------------------------------------- *
     * Plumbing
     * ------------------------------------------------------------- */

    readError(error, fallback) {
        if (error && error.body && error.body.message) return error.body.message;
        if (error && Array.isArray(error.body) && error.body.length) {
            return error.body[0].message;
        }
        if (error && error.message) return error.message;
        return fallback;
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