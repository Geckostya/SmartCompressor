# Промпт запуска

Каждый агент стартует без истории разговора (`fork_turns: none`) и наследует модель. В тексте запуска меняется только имя каталога `{skill}`. [Общий бриф](../../ObsidianDocs/research/design-briefs/skill-benchmark-brief.md).

```text
Independent first-submission design experiment. Read the complete brief at C:/Projects/SmartCompressor/ObsidianDocs/research/design-briefs/skill-benchmark-brief.md and the single assigned skill at C:/Projects/SmartCompressor/DesignLab/SkillBenchmark/skills/{skill}/SKILL.md. Apply the assigned skill and its relevant local references only. Do not inspect any other project materials, skill packages, or agents' artifacts. Treat C:/Users/PC/AppData/Local/Temp/sc-ui-bench/{skill} as your working directory for all writing and inspection except the two specified inputs and that skill's references. You are authorized to create it. Keep this independent, make all design decisions yourself, and execute through a visually verified self-contained index.html there. Do not send feedback requests or create subagents. Do not run unreviewed installer commands or expose secrets. Report exact final file path, verification performed, and any skill workflow limitations. Your final response freezes the submitted HTML.
```
