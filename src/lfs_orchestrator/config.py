"""Загрузка конфигурации: YAML (задачи) + .env (настройки)."""
from __future__ import annotations

import os
from pathlib import Path
from typing import Any

import yaml
from pydantic_settings import BaseSettings, SettingsConfigDict

from .task import Task


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_prefix="LFS_", extra="ignore")

    # Orchestrator
    orch_host: str = "0.0.0.0"
    orch_port: int = 8000
    orch_log_level: str = "INFO"

    # Storage
    db_path: str = "/data/orchestrator.db"
    logs_dir: str = "/logs"

    # LFS
    root: str = "/mnt/lfs"
    sources: str = "/mnt/lfs/sources"

    # Executor
    executor: str = "local"
    ssh_host: str = ""
    ssh_user: str = "root"
    ssh_key: str = ""

    # Parallelism
    max_parallel: int = 4
    run_tests: bool = False
    stop_on_error: bool = True


def load_settings() -> Settings:
    return Settings()


def _deep_merge(base: dict, patch: dict) -> dict:
    out = dict(base)
    for key, value in (patch or {}).items():
        if isinstance(value, dict) and isinstance(out.get(key), dict):
            out[key] = _deep_merge(out[key], value)
        else:
            out[key] = value
    return out


def _load_raw(yaml_path: str | Path) -> dict:
    """Читает YAML; при `extends` подмешивает базовый конфиг.

    Дочерний конфиг задаёт вариант сборки: `keep_phases` оставляет нужные
    фазы из базового файла (порядок сохраняется), а `phases` дополняет или
    переопределяет их.
    """
    path = Path(yaml_path)
    with open(path, encoding="utf-8") as f:
        data = yaml.safe_load(f) or {}

    extends = data.get("extends")
    if not extends:
        return data

    base = _load_raw(path.parent / extends)
    phases = dict(base.get("phases") or {})
    keep = data.get("keep_phases")
    if keep is not None:
        phases = {name: cfg for name, cfg in phases.items() if name in keep}
    phases.update(data.get("phases") or {})

    merged = _deep_merge(base, data)
    merged["phases"] = phases
    merged.pop("extends", None)
    merged.pop("keep_phases", None)
    return merged


def list_variants(config_dir: str | Path) -> list[dict[str, str]]:
    """Варианты сборки — YAML-конфиги с полем `title`."""
    out: list[dict[str, str]] = []
    for path in sorted(Path(config_dir).glob("*.yaml")):
        try:
            data = _load_raw(path)
        except Exception:
            continue
        title = data.get("title")
        if not title:
            continue
        rel = path.as_posix()
        if not rel.startswith("config/"):
            rel = f"{Path(config_dir).as_posix()}/{path.name}"
        out.append({"id": rel, "title": str(title)})
    return out


def load_tasks_config(yaml_path: str | Path) -> tuple[dict[str, dict], dict[str, Any]]:
    """
    Загружает YAML с фазами/задачами.
    Возвращает (tasks_by_phase, defaults).
    """
    data = _load_raw(yaml_path)

    defaults = data.get("defaults", {})
    phases = data.get("phases", {})

    parsed_phases: dict[str, dict] = {}
    for phase_name, phase_cfg in phases.items():
        tasks: list[Task] = []
        for task_name, task_cfg in (phase_cfg.get("tasks") or {}).items():
            tasks.append(Task(
                name=task_name,
                phase=phase_name,
                script=task_cfg["script"],
                args=task_cfg.get("args", []),
                deps=task_cfg.get("deps", []),
                env={**defaults.get("env", {}), **task_cfg.get("env", {})},
                timeout=task_cfg.get("timeout", defaults.get("timeout", 7200)),
                retries=task_cfg.get("retries", defaults.get("retries", 0)),
                sbu_estimate=task_cfg.get("sbu_estimate", 0.0),
                # исполнитель: задача → фаза → пусто (общий из настроек)
                executor=task_cfg.get("executor", phase_cfg.get("executor", "")),
            ))
        parsed_phases[phase_name] = {
            "name": phase_cfg.get("name", phase_name),
            "max_parallel": phase_cfg.get("max_parallel", defaults.get("max_parallel")),
            "tasks": tasks,
        }

    return parsed_phases, defaults


def filter_phases(parsed_phases: dict, phases_to_run: list[str]) -> list[Task]:
    """Возвращает плоский список задач из указанных фаз."""
    tasks: list[Task] = []
    for phase_name in phases_to_run:
        if phase_name not in parsed_phases:
            raise ValueError(f"Неизвестная фаза: {phase_name}")
        tasks.extend(parsed_phases[phase_name]["tasks"])
    return tasks