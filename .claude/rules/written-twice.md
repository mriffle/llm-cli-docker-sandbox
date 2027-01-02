---
paths:
  - "src/**/*.sh"
  - "src/**/*.ps1"
  - "src/assets/*-sandbox"
  - "tests/unit/copies.bats"
---

# Rules that are written more than once

An installer and a launcher are each one piped file, and there are two languages.
Half of what the reviews of the Apptainer work found was a rule corrected in one of
its places and not in the other.

**What the installer and the launcher both need is written once**, in
`src/lib/shared.sh` and `src/ps/shared.ps1`, which `tools/build.sh` splices into both
(`# @include`), so a built installer has that text twice. Definitions only: they
arrive above a launcher's last line. **A rule that both sides need goes there, and is
never written out a second time.** `tests/unit/copies.bats` has the list of names and
fails when one is defined anywhere else under `src/`, when a side stops including its
file, or when a file gains anything that runs.

Still written twice, in different shapes, and held by nothing but each
side's own tests. Before changing one, open the other:
`state_dir` / `manifest_dir` (the one pair `copies.bats` still compares);
`private_dir`; deleting a login through a link (`led_to`, `link_unread`,
`no_login_dir`, `remove_through` in the installer, written out in
`apptainer_delete_profile` in the launcher); the login lock
(`apptainer_login_hold` and the installer's `apptainer_login_in_use`);
which option Apptainer refuses (`apptainer_doctor_why`,
`explain_no_container`); whether a container shares the host's namespaces
(`apptainer_ns_shared`, and inline in `protections_check`); cutting the
environment down before `apptainer` (`apptainer_env_scrub`,
`apptainer_clean`); Codex's latest version (twice in `codex-sandbox`, once
in `src/codex.sh`); and in PowerShell `Assert-PowerShell` and
`Assert-Programs`, whose messages differ on purpose.

**bash and PowerShell.** The PowerShell launcher and installer mirror the
bash ones for everything a Docker user on Windows meets. A fix to one of
these is a fix to both, with a test in `tests/integration/powershell.bats`
beside the one in the bash file:

| bash | PowerShell |
|---|---|
| `workdir_refusal`, `home_refusal`, `docker_tty_args`, `host_workdir`, `container_workdir`, `reserved_container_path` | `Get-WorkdirRefusal`, `Get-HomeRefusal`, `Get-TtyArgs`, `Get-HostWorkdir`, `Get-ContainerWorkdir`, `Test-ReservedContainerPath` |
| `resolve_host_path`, `host_mount_check`, `host_mount_note`, `host_mount_args` | `Resolve-HostPath` and `Resolve-LinkPath`, `Get-HostMountReason`, `Get-HostMountNote`, `Get-HostMountArgs` |
| `git_url_host`, `git_url_user`, `git_find_hosts`, `git_cred_settings`, `git_host_fill` (with `git_knows`, `git_asks_alike`), `git_repo_passed`, `git_repo_note`, `git_session_env` | `Get-GitUrlHost`, `Get-GitUrlUser`, `Get-GitOriginHosts`, `Get-GitCredentialSettings`, `Get-GitCredential` (with `Get-GitCredentialView`, `Get-GitAskDir`), `Get-GitRepoPassedOver`, `Write-GitRepoHelperNote`, `Get-GitEnvArgs` |
| `profile_valid`, `config_volume_name`, `profile_names`, `ensure_profile_volume`, `agent_profile_prepare`, `list_profiles`, `delete_profile` | `Test-ProfileName`, `Get-ConfigVolumeName`, `Get-ProfileNames`, `Assert-ProfileVolume`, `Initialize-AgentProfile`, `Show-Profiles`, `Remove-Profile` |
| `gpu_probe`, `gpu_args`, `nest_probe`, `nest_resolve`, `nest_args` | `Invoke-GpuProbe`, `Get-GpuArgs`, `Invoke-NestProbe`, `Resolve-NestArgs`, `Get-NestArgs` |
| `runtime_refusal`, `doctor`, `do_upgrade`, `update_check`, `launcher_main` | `Get-RuntimeRefusal`, `Show-Doctor`, `Invoke-Upgrade`, `Test-SandboxUpdate`, `Invoke-LauncherMain` |
| `codex_src_dir` (`codex-sandbox`) | `Get-CodexSrcDir` (`codex-sandbox.ps1`) |
| installer: `remembered_dir`, `shadowing_launcher`, `manifest_write`, `install_asset`, `build_image`, `do_install`, `do_check`, `do_uninstall`, `purge_find_vols`, `purge_no_docker`, `purge_unrecorded`, `purge_delete` | `Get-InstallDir`, `Get-OtherLauncher`, `Write-Manifest`, `Install-Asset`, `Invoke-Build`, `Install-Sandbox`, `Invoke-Check`, `Invoke-Uninstall`, `Find-PurgeVolumes`, `Stop-PurgeWithoutDocker`, `Invoke-PurgeUnrecorded`, `Remove-PurgeVolumes` |
