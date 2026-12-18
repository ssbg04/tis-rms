'use strict';

/**
 * Lightweight zero-dependency async concurrency limiter (semaphore queue).
 * Prevents CPU/RAM spikes when multiple heavy OCR or PDF rendering jobs run simultaneously.
 */
class TaskQueue {
    constructor(concurrency = 2) {
        this.concurrency = Math.max(1, Number(concurrency) || 2);
        this.activeCount = 0;
        this.queue = [];
    }

    run(taskFn) {
        return new Promise((resolve, reject) => {
            const execute = async () => {
                this.activeCount++;
                try {
                    const result = await taskFn();
                    resolve(result);
                } catch (err) {
                    reject(err);
                } finally {
                    this.activeCount--;
                    this._next();
                }
            };

            if (this.activeCount < this.concurrency) {
                execute();
            } else {
                this.queue.push(execute);
            }
        });
    }

    _next() {
        if (this.activeCount < this.concurrency && this.queue.length > 0) {
            const nextTask = this.queue.shift();
            if (nextTask) nextTask();
        }
    }

    getStats() {
        return {
            concurrency: this.concurrency,
            active: this.activeCount,
            queued: this.queue.length
        };
    }
}

const maxConcurrentOcr = Math.max(1, parseInt(process.env.MAX_CONCURRENT_OCR || '2', 10) || 2);
const ocrQueue = new TaskQueue(maxConcurrentOcr);

module.exports = { TaskQueue, ocrQueue };
