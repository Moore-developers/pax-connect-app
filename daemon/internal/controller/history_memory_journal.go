package controller

import (
	"path/filepath"

	"pax-connect/daemon/internal/historystore"
)

// ConfigureMemoryJournal switches logs, traffic, and ingest jobs onto a shared
// zero-disk in-memory observation ring (Stage 1 single-process pax-engine).
// Call before ConfigureHistoryLogs, ConfigureHistoryTraffic, and ConfigureHistoryIngest.
func (c *Controller) ConfigureMemoryJournal(journal *historystore.MemoryJournal) {
	c.mu.Lock()
	c.memoryJournal = journal
	c.mu.Unlock()
}

func (c *Controller) openLogsJournal(historyDir string, owner uint32) (logsJournal, error) {
	if c.memoryJournal != nil {
		return c.memoryJournal, nil
	}
	return historystore.OpenJournal(historyDir, owner)
}

func (c *Controller) openTrafficJournal(historyDir string, owner uint32) (trafficJournal, error) {
	if c.memoryJournal != nil {
		return c.memoryJournal, nil
	}
	return historystore.OpenJournal(historyDir, owner)
}

func (c *Controller) openIngestJournal(directory string, owner uint32) (ingestJournal, error) {
	if c.memoryJournal != nil {
		return c.memoryJournal, nil
	}
	return historystore.OpenJournal(filepath.Join(directory, "history"), owner)
}
