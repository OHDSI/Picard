# Export Filename Prefix for a Task

Single definition of the prefix that
[`importAndBind`](https://ohdsi.github.io/Picard/reference/importAndBind.md)
prepends to every merged file so outputs from different tasks cannot
collide. A leading numeric segment is used as-is (`"01_demographics"`
-\> `"01"`); anything else is slugified from the whole task name
(`"demographics"` -\> `"demographics"`, `"my_task"` -\> `"my-task"`).

Two task folders whose prefixes are equal would write to the same merged
filename, so this is also what
[`validateTaskIndices`](https://ohdsi.github.io/Picard/reference/validateTaskIndices.md)
compares — both must agree, which is why the computation lives in one
place.

## Usage

``` r
taskExportPrefix(taskName)
```

## Arguments

- taskName:

  Character vector of task folder names.

## Value

Character vector of export prefixes, same length as `taskName`.
