// RV64GC in-order pipeline. All records crossing stage boundaries are packed.
package CoreTypes;
typedef logic [1:0] u2_t;
typedef logic [2:0] u3_t;
typedef logic [4:0] u5_t;
typedef logic [5:0] u6_t;
typedef logic [6:0] u7_t;
typedef logic [7:0] u8_t;
typedef logic [15:0] u16_t;
typedef logic [31:0] u32_t;
typedef logic [63:0] u64_t;
typedef logic [127:0] u128_t;
typedef logic [255:0] u256_t;
typedef logic signed [31:0] s32_t;
typedef logic signed [63:0] s64_t;

localparam u8_t CORE_MUL_LATENCY = 4;
localparam u8_t CORE_DIV_LATENCY = 13;

localparam u8_t FP_RM_RNE = 0;
localparam u8_t FP_RM_RTZ = 1;
localparam u8_t FP_RM_RDN = 2;
localparam u8_t FP_RM_RUP = 3;
localparam u8_t FP_RM_RMM = 4;
localparam u8_t FP_RM_DYN = 7;

localparam u8_t FP_FFLAG_NX = 1;
localparam u8_t FP_FFLAG_UF = 2;
localparam u8_t FP_FFLAG_OF = 4;
localparam u8_t FP_FFLAG_DZ = 8;
localparam u8_t FP_FFLAG_NV = 16;

typedef struct packed {
    logic sign;
    logic zero;
    logic subnormal;
    logic inf;
    logic nan;
    logic snan;
    s32_t exponent;
    u64_t significand;
    u64_t raw;
} FpuUnpacked;

typedef struct packed {
    u64_t value;
    u8_t flags;
} FpuResult;

typedef struct packed {
    logic direct;
    u64_t value;
    u8_t flags;
    logic sign;
    u256_t magnitude;
    s32_t scale;
} FpuArithResult;
localparam u8_t CORE_ALU_ADD = 0;
localparam u8_t CORE_ALU_SUB = 1;
localparam u8_t CORE_ALU_SLL = 2;
localparam u8_t CORE_ALU_SLT = 3;
localparam u8_t CORE_ALU_SLTU = 4;
localparam u8_t CORE_ALU_XOR = 5;
localparam u8_t CORE_ALU_SRL = 6;
localparam u8_t CORE_ALU_SRA = 7;
localparam u8_t CORE_ALU_OR = 8;
localparam u8_t CORE_ALU_AND = 9;

localparam u8_t CORE_BR_NONE = 0;
localparam u8_t CORE_BR_EQ = 1;
localparam u8_t CORE_BR_NE = 2;
localparam u8_t CORE_BR_LT = 3;
localparam u8_t CORE_BR_GE = 4;
localparam u8_t CORE_BR_LTU = 5;
localparam u8_t CORE_BR_GEU = 6;

localparam u8_t CORE_MDU_NONE = 0;
localparam u8_t CORE_MDU_MUL = 1;
localparam u8_t CORE_MDU_MULH = 2;
localparam u8_t CORE_MDU_MULHSU = 3;
localparam u8_t CORE_MDU_MULHU = 4;
localparam u8_t CORE_MDU_DIV = 5;
localparam u8_t CORE_MDU_DIVU = 6;
localparam u8_t CORE_MDU_REM = 7;
localparam u8_t CORE_MDU_REMU = 8;

localparam u8_t CORE_ERR_NONE = 0;
localparam u8_t CORE_ERR_ILLEGAL_INSTRUCTION = 1;
localparam u8_t CORE_ERR_INSTRUCTION_MISALIGNED = 2;
localparam u8_t CORE_ERR_LOAD_MISALIGNED = 3;
localparam u8_t CORE_ERR_STORE_MISALIGNED = 4;

localparam int unsigned CORE_BTB_ENTRIES = 64;

typedef struct packed {
    u64_t next_pc;
    logic hit;
    logic taken;
} BranchPrediction;

typedef struct packed {
    u64_t pc;
    u64_t target;
    u64_t actual_next_pc;
    u64_t predicted_next_pc;
    logic predicted_hit;
    logic conditional;
    logic taken;
} BranchUpdate;

typedef struct packed {
    u64_t prediction_count;
    u64_t misprediction_count;
    u64_t btb_hit_count;
} BranchPredictorStats;

typedef struct packed {
    logic legal;
    logic writes_rd;
    logic writes_frd;
    logic use_rs1;
    logic use_rs2;
    logic use_frs1;
    logic use_frs2;
    logic use_frs3;
    logic use_imm;
    logic word_op;
    logic is_lui;
    logic is_auipc;
    logic is_jal;
    logic is_jalr;
    logic is_branch;
    logic is_load;
    logic is_store;
    logic is_fence;
    logic is_muldiv;
    logic is_fpu;
    logic is_float_mem;
    logic is_system;
    u5_t rd;
    u5_t rs1;
    u5_t rs2;
    u5_t frs3;
    u8_t alu_op;
    u8_t branch_op;
    u8_t mem_width;
    logic mem_unsigned;
    u8_t muldiv_op;
    u32_t inst;
    u64_t imm;
} CoreDecodedInst;

typedef struct packed {
    logic valid;
    u64_t pc;
    u64_t predicted_next_pc;
    logic prediction_hit;
    u8_t fetch_fault;
    logic high_half;
    u32_t inst;
} CoreIfIdStage;

typedef struct packed {
    logic valid;
    u64_t pc;
    u64_t predicted_next_pc;
    logic prediction_hit;
    u8_t fetch_fault;
    logic high_half;
    u64_t rs1_value;
    u64_t rs2_value;
    u64_t frs1_value;
    u64_t frs2_value;
    u64_t frs3_value;
    u32_t raw;
    CoreDecodedInst dec;
} CoreIdExStage;

typedef struct packed {
    logic valid;
    u64_t pc;
    u32_t inst;
    logic writes_rd;
    logic writes_frd;
    u5_t rd;
    u64_t result;
    logic is_load;
    logic is_store;
    logic is_float_mem;
    u8_t mem_width;
    logic mem_unsigned;
    u64_t mem_addr;
    u64_t store_data;
    u8_t fflags;
    logic system;
    logic fence_i;
    logic atomic;
    u64_t source;
    logic error;
    u8_t error_code;
    u64_t error_value;
} CoreExMemStage;

typedef struct packed {
    logic valid;
    u64_t pc;
    u32_t inst;
    logic writes_rd;
    logic writes_frd;
    u5_t rd;
    u64_t wb_data;
} CoreMemWbStage;

typedef struct packed {
    u8_t code;
    u64_t pc;
    u32_t inst;
    u64_t value;
} CoreTrap;

typedef struct packed {
    logic pending;
    u64_t pa;
    logic rmw;
    u64_t original;
    u64_t updated;
    logic reserved;
    u64_t address;
    u8_t width;
} CoreMemoryState;

typedef struct packed {
    u64_t cycle_count;
    u64_t instret_count;
    u64_t next_fetch_pc;
    logic if_id_valid;
    logic id_ex_valid;
    logic ex_mem_valid;
    logic mem_wb_valid;
    logic muldiv_busy;
    u32_t muldiv_remaining;
    logic fpu_busy;
    u8_t fflags;
    u8_t frm;
    logic error_pending;
    u8_t error_code;
    u64_t error_pc;
    u32_t error_inst;
    u64_t error_value;
} CoreStatus;

// Internal trap codes retain the simulator's original stop reasons. Privilege
// translates them to the architectural mcause/scause encodings.
localparam u8_t TRAP_BREAKPOINT = 5;
localparam u8_t TRAP_ECALL = 6;
localparam u8_t TRAP_I_ACCESS = 7;
localparam u8_t TRAP_L_ACCESS = 8;
localparam u8_t TRAP_S_ACCESS = 9;
localparam u8_t TRAP_I_PAGE = 12;
localparam u8_t TRAP_L_PAGE = 13;
localparam u8_t TRAP_S_PAGE = 15;

typedef struct packed {
    u64_t hartid;
    u8_t mode;
    u64_t status;
    u64_t satp;
    u64_t medeleg;
    u64_t mideleg;
    u64_t mie;
    u64_t mip;
    u64_t mtvec;
    u64_t stvec;
    u64_t mscratch;
    u64_t sscratch;
    u64_t mepc;
    u64_t sepc;
    u64_t mcause;
    u64_t scause;
    u64_t mtval;
    u64_t stval;
    u8_t mcounteren;
    u8_t scounteren;
    logic mfiom;
    logic sfiom;
} CoreCsrs;
typedef struct packed {
    logic system;
    u8_t irq;
    u8_t fault;
    u32_t inst;
    u32_t raw;
    u64_t pc;
    u64_t value;
    u64_t source;
    u64_t pins;
    u64_t cycles;
    u64_t retired;
    u64_t mtime;
    u8_t fcsr;
} CoreSystemIn;
typedef struct packed {
    CoreCsrs state;
    logic redirect;
    u64_t target;
    u8_t fault;
    u64_t tval;
    u64_t result;
    u64_t cycles;
    u64_t retired;
    u8_t fcsr;
} CoreSystemOut;
typedef struct packed {
    logic valid;
    u64_t va;
    u64_t satp;
    u8_t mode;
    logic sum;
    logic mxr;
    logic fetch;
    logic store;
} CoreTranslate;
typedef struct packed {
    logic ready;
    u8_t fault;
    u64_t pa;
} CorePhysical;

// Byte-addressed L1D operation. The payload and response are right justified.
typedef struct packed {
    u64_t addr, data;
    u8_t width;
    logic store, atomic;
    u8_t kind;
} CacheAccess;

typedef logic [511:0] CacheLine;
typedef struct packed {
    u64_t i_fills, d_hits, d_misses, invalidations, l2_hits, l2_misses;
    u64_t replacements, writes, sc_success, sc_fail, amo, contention;
} CoherenceStats;

endpackage
