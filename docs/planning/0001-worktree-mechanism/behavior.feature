# behavior.feature — the worktree MECHANISM seam
#
# swe answers WHERE a run happens (a linked checkout + its planning directory).
# It must not answer HOW: keying that to `wt` is the branching strategy of the
# version-control driver leaking into the isolation axis. This feature confines
# every driver command to one adapter file and makes the choice explicit.

Feature: One seam for the worktree mechanism
  Scenario: No driver command outside the adapter
    Given the swept shell sources every file under lib/
    Then `wt ` and `but worktree` and `git worktree` appear only in lib/we-mechanism.sh
    And lib/workspace.sh calls `we_create`, `we_for_branch` and `we_remove` instead

  Scenario: Auto-detection in a GitButler repository
    Given a git repository whose `but config target` answers
    And `but` resolves on PATH
    When the mechanism is resolved with no override
    Then it is `but`

  Scenario: Auto-detection falls back to git
    Given a git repository with no GitButler project
    When the mechanism is resolved with no override
    Then it is `git`

  Scenario: The override always wins
    Given `SWE_WORKTREE_BACKEND` is set to a supported mechanism
    When the mechanism is resolved
    Then that mechanism is used even when detection would answer otherwise
    And an unsupported value is refused with a named reason, not silently ignored

  Scenario: Create through the but mechanism
    Given a repository with a GitButler project
    When a working environment is created for a new branch from a base
    Then `but worktree new` is invoked with the branch and the base
    And the printed path is the working environment
    And no `wt` command runs

  Scenario: Create through the git mechanism
    Given a repository without a GitButler project
    When a working environment is created for a new branch from a base
    Then `wt switch --create` is invoked with the same branch and base
    And the printed path is the working environment

  Scenario: A failing mechanism falls back instead of failing the run
    Given the but mechanism is selected
    And `but worktree new` fails
    When a working environment is created
    Then the git mechanism creates it instead
    And the result carries a warning naming the fallback
    And the run continues

  Scenario: Removal goes through the same seam
    Given a working environment created by either mechanism
    When the run is removed
    Then the mechanism that owns the path is asked to remove it
    And a surviving path is still reported as a failure

  Scenario: Lookup and detached checkouts stay mechanism-neutral
    Given a branch checked out in some working environment
    Then `we_for_branch` finds its path without naming a mechanism
    And a detached checkout is still reported as such
