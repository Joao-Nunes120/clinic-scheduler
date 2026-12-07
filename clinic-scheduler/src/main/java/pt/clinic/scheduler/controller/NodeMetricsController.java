package pt.clinic.scheduler.controller;

import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

import pt.clinic.scheduler.execution.NodeTaskExecutor;

@RestController
public class NodeMetricsController {

    private final NodeTaskExecutor nodeTaskExecutor;

    public NodeMetricsController(NodeTaskExecutor nodeTaskExecutor) {
        this.nodeTaskExecutor = nodeTaskExecutor;
    }

    @GetMapping("/node/metrics")
    public NodeTaskExecutor.NodeMetrics getMetrics() {
        return nodeTaskExecutor.getMetrics();
    }
}