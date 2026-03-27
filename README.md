# Documentation for Screening Abstracts with GPT-5

This codebase is used for screening abstracts with GPT-5.

## Models and Configuration
The used models are:
- `gpt-5-mini`
- `gpt-5`

With the following configurations:
- `-c 16384`  
  Maximum context tokens per batch (generous)
- `-n 12000`  
  Maximum output tokens per batch (generous)
- `--temp 0`  
  Purely deterministic
- `--no-display-prompt`  
  Prompt is not displayed
- `--no-perf`  
  Performance stats are not displayed
- `--no-conv`  
  No conversation, plain completion
- `-st`  
  Single turn, stops after one answer
  
These can be found in the `call_gpt` function in `screening_functions.R`.

## File Structure

```text
.Renviron

scripts/
  screening_pipeline.R
  screening_functions.R

inputs/
  abstracts.txt
  screening_instructions.txt

outputs/
  <to be filled>
```

## Before First Usage
Set the OpenAI API key in the `.Renviron` file.

## Files

### `scripts/screening_pipeline.R`
This is the starting point of the screening process. Execute the whole file.

#### Configuration
- `project_dir <- <directory of project>`
- `abstract_file <- <filename of abstract file>`  
  Located in the `inputs` folder
- `instruction_file <- <filename of instructions file>`  
  Located in the `inputs` folder
- `model <- "gpt-5-mini"` or `"gpt-5"`
- `k <- <number of abstracts per batch>`  
  Works best with `1`

### `scripts/screening_functions.R`
Contains all functions relevant for the screening process.

### `inputs/screening_instructions.txt`
Prompt for the LLM, including JSON output format.

### `inputs/abstracts.txt`
Contains all abstracts to be screened, separated by two blank lines.

## Output Files

### `outputs/<exp_output_folder_name>/`
Contains all produced outputs.

#### `outputs/<exp_output_folder_name>/logs/pipeline.out`
Outcome of each batch.

#### `outputs/<exp_output_folder_name>/faulty_json/`
Contains the LLM outputs that failed to convert to JSON.

#### `outputs/<exp_output_folder_name>/results.csv`
Screening results. Download and open in Excel.
