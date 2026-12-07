package pt.clinic.scheduler.execution;

import java.util.concurrent.CompletableFuture;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.atomic.LongAdder;
import java.util.function.Supplier;

import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.stereotype.Component;

@Component
public class NodeTaskExecutor {

    public enum TaskType {
        AVAILABILITY,
        BOOKING
    }

    private final ThreadPoolExecutor executor;

    private final TaskMetrics availabilityMetrics = new TaskMetrics();
    private final TaskMetrics bookingMetrics = new TaskMetrics();

    public NodeTaskExecutor(
            @Qualifier("nodeExecutor") ThreadPoolExecutor executor) {
        this.executor = executor;
    }

    public <T> CompletableFuture<T> submit(
            TaskType type,
            Supplier<T> task) {

        TaskMetrics metrics = metricsFor(type);
        long submittedAt = System.nanoTime();

        try {
            return CompletableFuture.supplyAsync(() -> {
                long startedAt = System.nanoTime();

                metrics.queueWaitNanos.add(startedAt - submittedAt);
                metrics.started.increment();

                try {
                    return task.get();
                } finally {
                    metrics.executionNanos.add(
                            System.nanoTime() - startedAt);
                    metrics.completed.increment();
                }
            }, executor);

        } catch (RejectedExecutionException exception) {
            metrics.rejected.increment();
            throw exception;
        }
    }

    private TaskMetrics metricsFor(TaskType type) {
        return switch (type) {
            case AVAILABILITY -> availabilityMetrics;
            case BOOKING -> bookingMetrics;
        };
    }

    public NodeMetrics getMetrics() {
        return new NodeMetrics(
                availabilityMetrics.snapshot(),
                bookingMetrics.snapshot(),
                executor.getQueue().size()
        );
    }

    private static class TaskMetrics {
        private final LongAdder started = new LongAdder();
        private final LongAdder completed = new LongAdder();
        private final LongAdder rejected = new LongAdder();
        private final LongAdder queueWaitNanos = new LongAdder();
        private final LongAdder executionNanos = new LongAdder();

        private TaskMetricsSnapshot snapshot() {
            return new TaskMetricsSnapshot(
                    started.sum(),
                    completed.sum(),
                    rejected.sum(),
                    queueWaitNanos.sum(),
                    executionNanos.sum()
            );
        }
    }

    public record TaskMetricsSnapshot(
            long started,
            long completed,
            long rejected,
            long queueWaitNanos,
            long executionNanos
    ) {
    }

    public record NodeMetrics(
            TaskMetricsSnapshot availability,
            TaskMetricsSnapshot booking,
            int queuedRequests
    ) {
    }
}