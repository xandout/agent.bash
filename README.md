# BashAgent

A lightweight command-line AI agent powered by Bash that executes tasks through natural language instructions using the DeepSeek API.

## Overview

## Screenshot

![BashAgent in action](image.png)

The agent executing commands in interactive mode.

`agent.bash` is a minimal AI agent implementation that leverages DeepSeek API to interpret natural language commands and execute them in a bash environment. It provides an interactive loop where users can describe tasks, and the agent will generate and execute the appropriate shell commands.

## Features

- **Natural Language Interface**: Describe what you want to do in plain English
- **Command Execution**: Automatically generates and runs bash commands
- **Interactive Mode**: Continuous conversation loop for multi-step tasks
- **Minimal Dependencies**: Pure bash implementation with curl for API calls
- **Tool System**: Extensible tool framework for file operations, network requests, text processing, and more
- **REPL Interface**: Interactive shell with command history and slash commands

## Requirements

- Bash 4.0+
- `curl`
- `jq`
- `sed`
- `grep`
- `python3` (optional, for Python tool)
- DeepSeek API key

## Installation

1. Clone the repository:
   ```bash
   git clone git@github.com:xandout/agent.bash.git
   cd agent.bash
   ```

2. Set your DeepSeek API key:
   ```bash
   export DEEPSEEK_API_KEY="your-api-key-here"
   ```

3. Make the script executable:
   ```bash
   chmod +x agent.bash
   ```

## Usage

### Interactive Mode
```bash
./agent.bash
```

Then type your instructions at the prompt. The agent will interpret your request, generate appropriate commands, and execute them.

### One-Shot Mode
```bash
./agent.bash "List all JSON files in the current directory and count them"
```

### REPL Commands
- `/help` - Show REPL help
- `/tools` - List enabled tools
- `/exit` - Quit
- `/<tool> JSON` - Call a tool directly, e.g. `/read_file {"path":"README.md"}`
- `!<cmd>` - Run a local shell command

## Available Tools

The agent comes with a comprehensive set of tools:

- **`read_file`** - Read a local file on disk
- **`write_file`** - Write content to a local file
- **`curl`** - Fetch a URL via HTTP/HTTPS
- **`sed`** - Apply sed scripts to files in-place
- **`jq`** - Transform JSON input using jq filters
- **`bash`** - Execute bash commands
- **`grep`** - Search for patterns in files/directories
- **`ping`** - Ping a host to check network connectivity
- **`reload_tools`** - Reload tools.json configuration
- **`echo`** - Echo a message to the terminal
- **`python`** - Execute Python code

## Configuration

### Environment Variables
- `DEEPSEEK_API_KEY`: Your DeepSeek API key (required)
- `DEEPSEEK_URL`: Override API base URL (optional, default: `https://api.deepseek.com`)
- `MODEL`: DeepSeek model to use (default: `deepseek-chat`)
- `BASH_ESCAPES`: Enable ANSI escape sequences (default: auto-detected)
- `NO_COLOR`: Disable color output
- `BASHAGENT_HISTORY_FILE`: Custom history file path (default: `~/.bashagent_history`)

### Command Line Options
- `--model MODEL`: Specify the DeepSeek model
- `--trace`: Enable bash trace mode
- `--bash-escapes`: Force ANSI escape sequence rendering
- `--no-bash-escapes`: Disable ANSI escape sequence rendering
- `--help`: Show usage information

## Examples

### File Operations
```
> Read the contents of README.md and count the lines
> Create a new file called test.txt with the content "Hello World"
> Find all .bash files in the current directory
```

### System Operations
```
> List all processes running on the system
> Check disk usage in the current directory
> Get the current date and time
```

### Network Operations
```
> Fetch the content of https://api.github.com
> Ping google.com to check connectivity
> Check if port 80 is open on localhost
```

### Text Processing
```
> Count the number of words in agent.bash
> Find all occurrences of "function" in tools.bash
> Replace "foo" with "bar" in all .txt files
```

## Project Structure

- `agent.bash` - Main agent script
- `tools.bash` - Tool implementations
- `tools.json` - Tool definitions for the AI
- `README.md` - This documentation

## Extending Tools

To add a new tool:

1. Add the tool definition to `tools.json`
2. Implement the tool function in `tools.bash` following the naming convention `tool_<name>`
3. The tool function should accept a JSON string as its only argument and return JSON output

## License

MIT

## Contributing

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Test thoroughly
5. Submit a pull request

## Troubleshooting

- **API Key Issues**: Ensure `DEEPSEEK_API_KEY` is set correctly
- **Permission Issues**: Make sure `agent.bash` is executable
- **Dependency Issues**: Verify all required commands are installed (`curl`, `jq`, `sed`, `grep`)
- **Tool Errors**: Check that `tools.json` and `tools.bash` are in the same directory as `agent.bash`