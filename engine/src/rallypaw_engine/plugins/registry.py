"""Declarative plugin discovery and registry via Python entry_points ('rallypaw.plugins')."""

from __future__ import annotations

import importlib.metadata
from typing import Any

from rallypaw_engine.models.v2 import PluginKind
from rallypaw_engine.plugins.sdk import PluginDescriptor, RallyPawPlugin

ENTRY_POINT_GROUP = "rallypaw.plugins"


class PluginRegistry:
    def __init__(self) -> None:
        self._factories: dict[str, type[RallyPawPlugin]] = {}
        self._descriptors: dict[str, PluginDescriptor] = {}

    def register(self, plugin_cls: type[RallyPawPlugin]) -> None:
        desc = getattr(plugin_cls, "descriptor", None)
        if not isinstance(desc, PluginDescriptor):
            raise TypeError(f"{plugin_cls!r} must define a class-level PluginDescriptor")
        self._factories[desc.plugin_id] = plugin_cls
        self._descriptors[desc.plugin_id] = desc

    def discover_entry_points(self, group: str = ENTRY_POINT_GROUP) -> list[str]:
        loaded: list[str] = []
        eps = importlib.metadata.entry_points()
        selected = eps.select(group=group) if hasattr(eps, "select") else eps.get(group, [])
        for ep in selected:
            plugin_cls = ep.load()
            self.register(plugin_cls)
            loaded.append(plugin_cls.descriptor.plugin_id)
        return loaded

    def list_descriptors(self, kind: PluginKind | None = None) -> list[PluginDescriptor]:
        items = list(self._descriptors.values())
        if kind is not None:
            items = [d for d in items if d.kind == kind]
        return sorted(items, key=lambda d: d.plugin_id)

    def create(self, plugin_id: str) -> RallyPawPlugin:
        if plugin_id not in self._factories:
            raise KeyError(f"Unknown RallyPaw plugin: '{plugin_id}'")
        return self._factories[plugin_id]()

    def to_summary_list(self) -> list[dict[str, Any]]:
        return [
            {
                "plugin_id": d.plugin_id,
                "version": d.version,
                "kind": d.kind,
                "description": d.description,
                "capabilities": d.capabilities,
                "config_schema": d.config_schema,
            }
            for d in self.list_descriptors()
        ]


def build_default_registry() -> PluginRegistry:
    reg = PluginRegistry()
    reg.discover_entry_points()
    return reg
