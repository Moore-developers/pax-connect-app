package aiprofile

import (
	"context"
	"time"
)

// Plan freezes provider-only edits against the currently observed CLI files.
func (m *Manager) Plan(ctx context.Context, r PlanRequest) (Plan, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if r.CLI != Codex && r.CLI != Claude && r.CLI != DSH || r.CLI == DSH && (m.usageOnlyDSH || !m.supportsDSH()) {
		return Plan{}, Unsupported
	}
	if ctx.Err() != nil {
		return Plan{}, ctx.Err()
	}
	if m.blocked {
		return Plan{}, RecoveryRequired
	}
	files, e := m.checkedObservation(r.CLI, r.InspectionID)
	if e != nil {
		return Plan{}, e
	}
	p := planned{Plan: Plan{ID: newID(), CLI: r.CLI, ProfileID: r.ProfileID, TargetPath: m.targetDir(r.CLI), ExpiresAt: time.Now().Add(time.Minute)}, request: r, before: files}
	if r.Restore || r.ClearLocal {
		p.ProfileID = ""
		if r.ClearLocal {
			p.files = clearLocalFiles(r.CLI, files)
			if r.WipeDirectory && r.BackupDirectory {
				p.BackupPath = m.home + "/.pax/" + string(r.CLI) + "-" + time.Now().Format("20060102-150405")
			}
		} else if base, hasBase, baseErr := m.loadBaseline(r.CLI); baseErr == nil && hasBase && base.HasOfficialLogin && m.validNativeSet(r.CLI, base.Files) {
			p.files = base.Files
		} else {
			p.files = stripThirdPartyOverrides(r.CLI, files)
		}
		p.request.TemplateRevision = 0
		for id, v := range m.plans {
			if time.Now().After(v.ExpiresAt) || v.CLI == r.CLI {
				delete(m.plans, id)
			}
		}
		if len(m.plans) >= 16 {
			return Plan{}, Expired
		}
		m.plans[p.ID] = p
		return p.Plan, nil
	}
	profile, ok := m.profiles[r.ProfileID]
	if !ok || profile.Revision != r.Revision {
		return Plan{}, Conflict
	}
	if profile.Kind == "native" {
		p.files, e = m.resolveNativeTargetFiles(profile, r.CLI, files)
	} else if r.Initialize {
		p.files, e = m.initializeAPI(r.CLI, files, profile.BaseURL, profile.Key, r.ModelID)
		p.Initializes = true
		p.TargetPath = m.targetDir(r.CLI)
	} else {
		p.files, e = m.resolveAPITargetFiles(r.CLI, files, profile.BaseURL, profile.Key, r.ModelID)
	}
	if e != nil {
		return Plan{}, e
	}
	p.BaseURL = profile.BaseURL
	p.connectionRevision = profile.ConnectionRevision
	if profile.Kind == "native" {
		p.request.TemplateRevision = 0
	}
	if !m.validNativeSet(r.CLI, p.files) {
		return Plan{}, StoreInvalid
	}
	for id, v := range m.plans {
		if time.Now().After(v.ExpiresAt) || v.CLI == r.CLI {
			delete(m.plans, id)
		}
	}
	if len(m.plans) >= 16 {
		return Plan{}, Expired
	}
	m.plans[p.ID] = p
	return p.Plan, nil
}

// Apply commits a frozen plan and retains durable evidence for interruption recovery.
func (m *Manager) Apply(ctx context.Context, r ApplyRequest) (Workspace, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if r.OperationID == "" || len(r.OperationID) > 128 {
		return Workspace{}, Invalid
	}
	p, ok := m.plans[r.PlanID]
	if !ok {
		if _, done := m.completedRestores[r.OperationID+":"+r.PlanID]; done {
			if e := m.repairEvents(ctx); e != nil {
				return Workspace{}, e
			}
			return m.workspace(ctx)
		}
		for _, cli := range clients {
			var a application
			if exists, e := m.readState("applied", string(cli), &a); e != nil {
				return Workspace{}, e
			} else if exists && a.OperationID == r.OperationID && a.PlanID == r.PlanID {
				if e := m.repairEvents(ctx); e != nil {
					return Workspace{}, e
				}
				return m.workspace(ctx)
			}
		}
		return Workspace{}, Expired
	}
	if m.usageOnlyDSH && p.CLI == DSH {
		return Workspace{}, Unsupported
	}
	var previous application
	exists, e := m.readState("applied", string(p.CLI), &previous)
	if e != nil {
		return Workspace{}, e
	}
	if exists && previous.OperationID == r.OperationID && previous.PlanID == r.PlanID {
		if e := m.repairEvents(ctx); e != nil {
			return Workspace{}, e
		}
		return m.workspace(ctx)
	}
	isUnbind := p.request.Restore || p.request.ClearLocal
	if _, done := m.completedRestores[r.OperationID+":"+r.PlanID]; isUnbind && done {
		if e := m.repairEvents(ctx); e != nil {
			return Workspace{}, e
		}
		return m.workspace(ctx)
	}
	if time.Now().After(p.ExpiresAt) {
		return Workspace{}, Expired
	}
	if m.blocked {
		return Workspace{}, RecoveryRequired
	}
	current, e := m.native(p.CLI)
	if e != nil {
		return Workspace{}, e
	}
	if !sameObservation(current, p.before) {
		return Workspace{}, Changed
	}
	if !isUnbind {
		profile, ok := m.profiles[p.ProfileID]
		if !ok || profile.Revision != p.request.Revision {
			return Workspace{}, Conflict
		}
		var expected []nativeFile
		if profile.Kind == "native" {
			expected, e = m.resolveNativeTargetFiles(profile, p.CLI, current)
		} else if p.request.Initialize {
			expected, e = m.initializeAPI(p.CLI, current, profile.BaseURL, profile.Key, p.request.ModelID)
		} else {
			expected, e = m.resolveAPITargetFiles(p.CLI, current, profile.BaseURL, profile.Key, p.request.ModelID)
		}
		if e != nil {
			return Workspace{}, e
		}
		if !sameFiles(expected, p.files) {
			return Workspace{}, Conflict
		}
	}
	// Freeze pre-Pax baseline once before overwriting an unmanaged CLI (preserves unsaved OAuth tokens).
	if !isUnbind && !exists {
		if e := m.ensureBaseline(p.CLI, current); e != nil {
			return Workspace{}, e
		}
	}
	// Preserve rotated OAuth refresh tokens of any active official account only after validation passes.
	if e := m.writeBackActiveOfficial(p.CLI, current); e != nil {
		return Workspace{}, e
	}
	// Full directory wipe (~/.claude + ~/.claude.json, or ~/.codex) with optional atomic backup.
	if p.request.ClearLocal && p.request.WipeDirectory {
		if _, e := m.backupAndWipeDirectory(p.CLI, p.request.BackupDirectory, p.BackupPath); e != nil {
			return Workspace{}, e
		}
		a := application{
			Schema:      2,
			PlanID:      r.PlanID,
			OperationID: r.OperationID,
			EventAt:     time.Now().UnixNano(),
		}
		if e = m.writeState(context.WithoutCancel(ctx), "applied", string(p.CLI), a); e != nil {
			return Workspace{}, e
		}
		m.recordCompletedRestore(context.WithoutCancel(ctx), p.CLI, r.OperationID, r.PlanID, a.EventAt)
		if e := m.repairEvents(context.WithoutCancel(ctx)); e != nil {
			return Workspace{}, e
		}
		return m.workspace(context.WithoutCancel(ctx))
	}
	// Sync Claude Keychain + .claude.json credentials when clearing, restoring baseline, or activating native profile.
	if p.CLI == Claude {
		if p.request.ClearLocal {
			if e := m.clearClaudeLocalCredentials(); e != nil {
				return Workspace{}, e
			}
		} else if p.request.Restore {
			if base, hasBase, baseErr := m.loadBaseline(Claude); baseErr == nil && hasBase && base.HasOfficialLogin {
				if e := m.restoreClaudeCredentials(officialSnapshot{
					ClaudeKeychain:     base.ClaudeKeychain,
					ClaudeOAuthAccount: base.ClaudeOAuthAccount,
				}); e != nil {
					return Workspace{}, e
				}
			}
		} else if prof, ok := m.profiles[p.ProfileID]; ok && prof.Kind == "native" {
			if snap, hasSnap, snapErr := m.loadOfficialSnapshot(prof.ID); snapErr == nil && hasSnap {
				if e := m.restoreClaudeCredentials(snap); e != nil {
					return Workspace{}, e
				}
			}
		}
	}

	if e := m.checkWorkspaceSize(ctx, r.ResultLimit, nil, ""); e != nil {
		return Workspace{}, e
	}
	var a application
	if isUnbind {
		source := "official_account"
		if p.request.ClearLocal {
			source = ""
		}
		a = application{
			Schema:      2,
			PlanID:      r.PlanID,
			OperationID: r.OperationID,
			EventAt:     time.Now().UnixNano(),
			EventSource: source,
		}
	} else {
		prof := m.profiles[p.ProfileID]
		a = application{EventSource: sourceOfEndpoint(p.CLI, prof.BaseURL), ConnectionDigest: connectionDigest(p.CLI, p.files), EventAt: time.Now().UnixNano(), EventName: prof.Name, EventMultiplier: prof.Multiplier, EventModels: prof.ModelMultipliers, Schema: 2, PlanID: r.PlanID, ProfileID: p.ProfileID, ConnectionRevision: p.connectionRevision, TemplateRevision: p.request.TemplateRevision, OperationID: r.OperationID, Files: p.files}
		if prof.Kind != "native" {
			a.Files = nil
		}
	}
	if sameFiles(current, p.files) {
		if e = m.writeState(ctx, "applied", string(p.CLI), a); e != nil {
			return Workspace{}, e
		}
		if isUnbind {
			m.recordCompletedRestore(ctx, p.CLI, r.OperationID, r.PlanID, a.EventAt)
		}
		if e := m.repairEvents(ctx); e != nil {
			return Workspace{}, e
		}
		return m.workspace(ctx)
	}
	tx := pending{Schema: 2, CLI: p.CLI, Directory: m.targetDir(p.CLI), Before: current, After: p.files, Application: a}
	if e = m.saveJournal(ctx, tx); e != nil {
		return Workspace{}, e
	}
	if p.Initializes {
		if e = m.prepareTargetDirectory(p.CLI); e != nil {
			if err := m.recover(); err != nil {
				m.blocked = true
				return Workspace{}, RecoveryRequired
			}
			return Workspace{}, e
		}
	}
	for i, f := range p.files {
		if sameFiles([]nativeFile{current[i]}, []nativeFile{f}) {
			continue
		}
		observed, err := m.native(p.CLI)
		expected := append([]nativeFile(nil), current...)
		copy(expected[:i], p.files[:i])
		if err != nil || !sameFiles(observed, expected) {
			e = Changed
			break
		}
		identityChanged := false
		for j := i; j < len(current); j++ {
			if observed[j].Identity != current[j].Identity {
				identityChanged = true
			}
		}
		if identityChanged {
			e = Changed
			break
		}
		if m.renameHook != nil {
			if e = m.renameHook(i); e != nil {
				break
			}
		}
		if e = m.replaceNative(p.CLI, f, current[i].Exists); e != nil {
			break
		}
	}
	if e != nil {
		if err := m.recover(); err != nil {
			m.blocked = true
			return Workspace{}, RecoveryRequired
		}
		var recovered application
		if ok, err := m.readState("applied", string(p.CLI), &recovered); err == nil && ok && recovered.OperationID == r.OperationID && recovered.PlanID == r.PlanID {
			if e := m.repairEvents(context.WithoutCancel(ctx)); e != nil {
				return Workspace{}, e
			}
			return m.workspace(context.WithoutCancel(ctx))
		}
		return Workspace{}, cause(e)
	}
	verified, err := m.native(p.CLI)
	if err != nil || !sameFiles(verified, p.files) {
		m.blocked = true
		return Workspace{}, RecoveryRequired
	}
	if e = m.writeState(context.WithoutCancel(ctx), "applied", string(p.CLI), a); e != nil {
		m.blocked = true
		return Workspace{}, Uncertain
	}
	if e = m.clearJournal(); e != nil {
		m.blocked = true
		return Workspace{}, Uncertain
	}
	if isUnbind {
		m.recordCompletedRestore(context.WithoutCancel(ctx), p.CLI, r.OperationID, r.PlanID, a.EventAt)
	}
	if e := m.repairEvents(context.WithoutCancel(ctx)); e != nil {
		return Workspace{}, e
	}
	return m.workspace(context.WithoutCancel(ctx))
}

func (m *Manager) recordCompletedRestore(ctx context.Context, cli CLI, operationID, planID string, at int64) {
	if m.completedRestores == nil {
		m.completedRestores = map[string]struct{}{}
	}
	if len(m.completedRestores) >= 32 {
		m.completedRestores = map[string]struct{}{}
	}
	m.completedRestores[operationID+":"+planID] = struct{}{}
	if at != 0 {
		_ = m.recordEvent(ctx, "restore:"+string(cli)+":"+operationID, cli, at, Attribution{ServiceSource: "official_account", Since: at / 1e6}, "restore")
	}
}
