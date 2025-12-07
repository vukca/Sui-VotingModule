/// Module: voting_module
/// author: Vuk Cabrilo
/// date: 2025-12-05
module voting_module::voting_module;

// === Imports ===
use std::string::{String};
use sui::package;
use sui::coin::{Self, Coin};
use sui::balance::{Self, Balance};
use sui::sui::SUI;

// === Errors ===
const E_ALREADY_VOTED: u64 = 1;
const E_INVALID_OPTION: u64 = 2;
const E_VOTING_CLOSED: u64 = 3;
const E_NOT_PUBLISHER: u64 = 4;
const E_DISTRIBUTE_ONLY_AFTER_CLOSE: u64 = 5;

// === Constants ===
// Max reward per proposal in MIST (10 SUI)
// Note: adjust as needed
const MAX_REWARD_PER_PROPOSAL: u64 = 10_000_000; // 10 SUI
const MIN_PROPOSAL_OPTIONS: u64 = 2; // Min options per proposal
const MAX_PROPOSAL_OPTIONS: u64 = 5; // Max options per proposal
// === Structs ===
// Developer proposal structure - these are immutable and are not elegible for rewards
// Note: we don't need to track the address -> option to vote for mapping here since we
// only care about total votes per option. Our concern is blocking the same address from voting
// mutliple times on the same proposal, hence why we track voters and let votes accumulate accordingly
public struct DevProposal has key {
    id: UID,
    title: String,
    description: String,
    options: vector<String>,
    votes: vector<u64>,         // votes for each option in proposal
    voters: vector<address>,    // addresses that have voted
    closed: bool,               // is voting closed for this proposal
}

// User proposal structure - users can create these and stake rewards based on vote counts
public struct UserProposal has key, store {
    id: UID,
    title: String,
    description: String,
    options: vector<String>,
    votes: vector<u64>,         // for all options
    voters: vector<address>,    // addresses that have voted
    stake_vault: Balance<SUI>,    // total staked SUI from voting
    creator: address,           // proposal creator address, later used for reward distribution
    closed: bool,               // is voting for this option closed
}

// Initializer struct for the voting module
struct VOTING_MODULE has key, drop {}
// Voting module registry to keep track of proposals
public struct VotingModule has key {
    id: UID,
    dev_proposals: vector<ID>,
    user_proposals: vector<ID>,
    global_closed: bool,        // if true, no new votes can be cast on any proposal
    vote_cost: u64,          // cost to vote in MIST (e.g., 1 SUI = 1_000_000 MIST)
}

// === Events ===

// === Method Aliases ===

// === Public Functions ===
// Create a new developer proposal (no reward pool)
public fun create_dev_proposal(
    publisher: &package::Publisher, // only package publisher can create dev proposals
    registry: &mut VotingModule,
    title: String,
    description: String,
    options: vector<String>,
    ctx: &mut TxContext
) {
    // Ensure only package publisher can create dev proposals
    assert!(package::from_package<VotingModule>(publisher), E_NOT_PUBLISHER);

    let opt_len = vector::length(&options);
    assert!(opt_len >= MIN_PROPOSAL_OPTIONS && opt_len <= MAX_PROPOSAL_OPTIONS, E_INVALID_OPTION);

    // initialize votes vector based on options count
    let votes = init_votes(opt_len);

    let proposal = DevProposal {
        id: object::new(ctx),
        title,
        description,
        options,
        votes,
        voters: vector::empty<address>(),
        closed: false,
    };

    vector::push_back(&mut registry.dev_proposals, object::id(&proposal));
    transfer::share_object(proposal);
}

// Create a new user proposal with a reward pool based on staked coins
#[allow(lint(public_entry))]
public entry fun create_user_proposal(
    registry: &mut VotingModule,
    title: String,
    description: String,
    options: vector<String>,
    ctx: &mut TxContext
) {
    let opt_len = vector::length(&options);
    assert!(opt_len >= 2 && opt_len <= 3, E_INVALID_OPTION);

    let sender = tx_context::sender(ctx);
    let votes = init_votes(opt_len);
    let vault = balance::zero<SUI>();

    let proposal = UserProposal {
        id: object::new(ctx),
        title,
        description,
        options,
        votes,
        voters: vector::empty<address>(),
        stake_vault: vault,
        creator: sender,
        closed: false,
    };

    vector::push_back(&mut registry.user_proposals, object::id(&proposal));
    transfer::share_object(proposal);
}

// Vote for a user proposal with staking
#[allow(lint(public_entry))]
public entry fun vote_user_proposal(
    proposal: &mut UserProposal,
    option_index: u64,
    stake: Coin<SUI>,
    ctx: &mut TxContext
) {
    let sender = tx_context::sender(ctx);
    assert!(!proposal.closed, E_VOTING_CLOSED);
    assert!(!has_voted(&proposal.voters, sender), E_ALREADY_VOTED);

    let opt_len = vector::length(&proposal.options);
    assert!(option_index < opt_len, E_INVALID_OPTION);

    // increment counter
    let current = *vector::borrow_mut(&mut proposal.votes, option_index);
    *vector::borrow_mut(&mut proposal.votes, option_index) = current + 1;

    // record voter
    vector::push_back(&mut proposal.voters, sender);

    // convert coin -> balance and join vault
    let bal = coin::into_balance(stake);
    balance::join(&mut proposal.stake_vault, bal);
}

// Vote for a developer proposal (no staking)
#[allow(lint(public_entry))]
public entry fun vote_dev_proposal(
    proposal: &mut DevProposal,
    option_index: u64,
    ctx: &mut TxContext
) {
    let sender = tx_context::sender(ctx);
    assert!(!has_voted(&proposal.voters, sender), E_ALREADY_VOTED);

    let opt_len = vector::length(&proposal.options);
    assert!(option_index < opt_len, E_INVALID_OPTION);

    let current = *vector::borrow_mut(&mut proposal.votes, option_index);
    *vector::borrow_mut(&mut proposal.votes, option_index) = current + 1;

    vector::push_back(&mut proposal.voters, sender);
}

// Allow package publisher to modify vote cost (on front-end)
#[allow(lint(public_entry))]
public entry fun modify_vote_cost_entry(
    registry: &mut VotingModule,
    new_cost: u64,
    publisher: &package::Publisher
) {
    modify_vote_cost(registry, new_cost, publisher);
}

// Add admin proposal (publisher-only)
#[allow(lint(public_entry))]
public entry fun add_dev_proposal(
    registry: &mut VotingModule,
    title: String,
    description: String,
    options: vector<String>,
    publisher: &package::Publisher,
    ctx: &mut TxContext
) {
    // Admin check
    assert!(package::from_package<VotingModule>(publisher), E_NOT_PUBLISHER);

    let opt_len = vector::length(&options);
    let votes = init_votes(opt_len);

    // Create proposal object
    let dp = DevProposal {
        id: object::new(ctx),
        title,
        description,
        options,
        votes,
        voters: vector::empty<address>(),
        closed: false,
    };

    // Save ID in registry BEFORE sharing object
    let dp_id = object::id(&dp);
    vector::push_back(&mut registry.dev_proposals, dp_id);

    // Now share the proposal globally
    transfer::share_object(dp);
}

// add user proposal
#[allow(lint(public_entry))]
public entry fun add_user_proposal(
    registry: &mut VotingModule,
    title: String,
    description: String,
    options: vector<String>,
    ctx: &mut TxContext
) {
    assert!(!registry.global_closed, E_VOTING_CLOSED);

    let opt_len = vector::length(&options);
    let votes = init_votes(opt_len);

    let up = UserProposal {
        id: object::new(ctx),
        title,
        description,
        options,
        votes,
        voters: vector::empty<address>(),
        closed: false,
        creator: tx_context::sender(ctx),
        stake_vault: balance::zero<SUI>(), // start empty
    };

    let up_id = object::id(&up);
    vector::push_back(&mut registry.user_proposals, up_id);

    transfer::share_object(up);
}

fun init(otw: VOTING_MODULE, ctx: &mut TxContext) {
    let publisher = package::claim(otw, ctx);
    transfer::public_transfer(publisher, tx_context::sender(ctx));

    let registry = VotingModule {
        id: object::new(ctx),
        dev_proposals: vector::empty<ID>(),
        user_proposals: vector::empty<ID>(),
        global_closed: false,
        vote_cost: 1_000_000,
    };

    transfer::share_object(registry);
}

// === View Functions ===

// === Admin Functions ===

// Admin: close all voting globally (publisher-only)
public fun close_voting(
    publisher: &package::Publisher,
    registry: &mut VotingModule
) {
    assert!(package::from_package<DevProposal>(publisher), E_NOT_PUBLISHER);
    registry.global_closed = true;
}

// Admin: distribute rewards to top 3 user proposals (publisher-only)
public entry fun distribute_rewards_top3(
    publisher: &package::Publisher,
    registry: &mut VotingModule,

    winner1: &mut UserProposal,
    winner2: &mut UserProposal,
    winner3: &mut UserProposal,

    ctx: &mut TxContext
) {
    assert!(package::from_package<UserProposal>(publisher), E_NOT_PUBLISHER);
    assert!(registry.global_closed, E_DISTRIBUTE_ONLY_AFTER_CLOSE);

    payout_winner(winner1, ctx);
    payout_winner(winner2, ctx);
    payout_winner(winner3, ctx);
}

// === Package Functions ===

// === Private Functions ===
// Initialize votes vector with zeros based on options length
fun init_votes(len: u64): vector<u64> {
    let mut votes = vector::empty<u64>();
    let mut i = 0;

    while (i < len) {
        vector::push_back(&mut votes, 0);
        i = i + 1;
    };

    votes
}

// address has voted
fun has_voted(voters: &vector<address>, who: address): bool {
    let len = vector::length(voters);
    let mut i = 0;
    while (i < len) {
        if (vector::borrow(voters, i) == &who) {
            return true
        };
        i = i + 1;
    };
    false
}

// winner payout helper
fun payout_winner(
    p: &mut UserProposal,
    ctx: &mut TxContext
) {
    p.closed = true;

    let vault_value = balance::value(&p.stake_vault);
    if (vault_value == 0) return;

    // apply payout cap
    let mut payout = vault_value;
    if (payout > MAX_REWARD_PER_PROPOSAL) payout = MAX_REWARD_PER_PROPOSAL;

    let bal = balance::split(&mut p.stake_vault, payout);
    let coin_reward = coin::from_balance(bal, ctx);

    transfer::public_transfer(coin_reward, p.creator);
}

fun modify_vote_cost(
    registry: &mut VotingModule,
    new_cost: u64,
    publisher: &package::Publisher
) {
    assert!(package::from_package<VotingModule>(publisher), E_NOT_PUBLISHER);
    registry.vote_cost = new_cost;
}

// === Test Functions ===