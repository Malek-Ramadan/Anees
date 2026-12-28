#pragma once
#include "runtime.h"
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/vm_purgable.h>
#include <sys/sysctl.h>
#include <algorithm>
#include <cstdint>

namespace q4 {
// Swap-outs are machine-wide and may arrive in several small notifications.
// Track their volume across batches and recover only after sustained headroom.
struct HotBudget {
    static constexpr unsigned full=16, maxAdaptive=128;
    static constexpr uint64_t MiB=1ULL<<20;
    static constexpr uint64_t maxDebt=256*MiB;
    unsigned slots=0,quiet=0;
    uint64_t lastSwapouts=0,debt=0;
    // Share the same kernel sample with the discardable tier. Unknown
    // telemetry must never allow either tier to expand.
    int level=0;
    uint64_t headroom=0,purgeable=0;
    bool swapped=false;
    Quant quant=defaultQuant;
    bool adaptive=false;
    unsigned choose(bool first,unsigned end,int pressure,uint64_t available,uint64_t swapouts){
        level=pressure;
        headroom=available;
        swapped=!first && swapouts!=lastSwapouts;
        // A Q4 slot across all layers costs 67.5 MiB. The warning tier
        // uses only the existing Metal banks. Never grow them in response
        // to a warning, and shrink further on new swap or low headroom.
        bool keepBank=adaptive && pressure==2 && end<=8192 &&
            (first ? available>=6144*MiB :
             slots>=12 && !swapped && !debt && available>=3072*MiB);
        // In IQ2 and IQ3, leave room for KV growth after the first 512 positions.
        const unsigned warning=quant==Quant::Q4 ? (keepBank?12:8) : (end<=512?12:11);
        const unsigned ceiling=end>24576?0:end>16384?4:end>8192?8:full;
        unsigned allowed=std::min(ceiling,pressure>=2?warning:full);
        if(pressure<=0 || pressure>=4 || available<2048*MiB) allowed=0;
        if(first){
            slots=std::min(allowed,available<5120*MiB?warning:full);
            debt=0;quiet=0;
        }else{
            const uint64_t delta=swapouts>lastSwapouts?swapouts-lastSwapouts:0;
            if(delta) debt=std::min(maxDebt,debt+std::min(delta,maxDebt/vm_page_size)*vm_page_size);
            else debt-=std::min(debt,4*MiB);
            if(delta || available<2688*MiB || allowed<=slots) quiet=0;
            else ++quiet;
            if(debt>=192*MiB) slots=0;
            else if(debt>=48*MiB) slots=std::min(slots,4u);
            else if(debt>=8*MiB) slots=std::min(slots,8u);
            // Avoid repeatedly rebuilding a cold pool. Recovery stays below
            // the initial budget even when the machine returns to normal.
            if(quiet>=16 && !debt && slots<8){
                slots=std::min(8u,slots+4);
                quiet=0;
            }
        }
        lastSwapouts=swapouts;
        return slots=std::min(slots,allowed);
    }
    // Choose a GPU-resident bank size up to 128 slots when adaptive caching is
    // enabled. Banks above 16 stay non-volatile during active turns so macOS
    // does not purge hot experts mid-reply while ample RAM is available, and
    // step down smoothly under memory pressure without oscillating.
    unsigned purgeCap=maxAdaptive,purgeCooldown=0;
    unsigned chooseMetal(bool first,unsigned end,uint64_t fixedBytes,uint64_t slotBytes,
                         unsigned currentSlots,unsigned recentPurges=0,uint64_t unallocatedBytes=0) {
        if(first){purgeCap=maxAdaptive; purgeCooldown=0;}
        if(!adaptive || level<=0 || level>=4 || end>8192 || debt>=192*MiB)
            return slots;
        static constexpr unsigned tiers[]={0,4,8,11,12,16,32,48,64,96,128};
        auto stepDown=[&](unsigned cur){
            unsigned lower=slots;
            for(unsigned tier:tiers) if(tier<cur && tier>=lower) lower=tier;
            return lower;
        };
        // Step down one tier and hold steady on purges, swap bursts, or tight
        // warning headroom so the cache never oscillates across resizes.
        if(recentPurges>=8 && currentSlots>full){
            purgeCap=std::min(purgeCap,stepDown(currentSlots));
            purgeCooldown=24;
        } else if(!first && currentSlots>full && (swapped || debt>=16*MiB || (level==2 && headroom<2560*MiB))){
            purgeCap=std::min(purgeCap,stepDown(currentSlots));
            purgeCooldown=24;
        } else if(purgeCooldown) {
            --purgeCooldown;
        }
        constexpr uint64_t target=5000000000ULL, ceiling=7600000000ULL;
        constexpr uint64_t osReserve=3072*MiB;
        const uint64_t effHeadroom=headroom>unallocatedBytes ? headroom-unallocatedBytes : 0;
        if(effHeadroom<=osReserve){
            if(currentSlots<=slots) return slots;
            const uint64_t deficit=osReserve-effHeadroom;
            const uint64_t drop=(deficit+slotBytes-1)/slotBytes;
            const uint64_t keep=currentSlots>drop?currentSlots-drop:0;
            unsigned picked=slots;
            for(unsigned tier:tiers) if(tier<=keep && tier>=picked) picked=tier;
            if(!first && picked<currentSlots){
                purgeCap=std::min(purgeCap,picked);
                purgeCooldown=24;
            }
            return picked;
        }
        const bool highCeiling=(level==1 || (level==2 && !first && effHeadroom>=3584*MiB)) &&
            !swapped && debt<16*MiB && effHeadroom>=3584*MiB;
        const uint64_t limit=highCeiling ? ceiling : target;
        if(fixedBytes>=limit) return slots;
        const uint64_t byBudget=(limit-fixedBytes)/slotBytes;
        const uint64_t baseSlots=std::max(slots,currentSlots);
        const uint64_t byHeadroom=baseSlots+(effHeadroom-osReserve)/slotBytes;
        const uint64_t cap=std::min<uint64_t>(purgeCap, (level==2 && first) ? 48u : maxAdaptive);
        // Never regrow during cooldown after stepping down.
        const uint64_t maxAllowed=purgeCooldown ? std::min<uint64_t>(cap,currentSlots) : cap;
        const uint64_t desired=std::min<uint64_t>({maxAllowed,byBudget,byHeadroom});
        unsigned picked=slots;
        for(unsigned tier:tiers) if(tier<=desired && tier>=picked) picked=tier;
        return picked;
    }
    unsigned update(bool first,unsigned end,uint64_t ownVolatileBytes=0){
        vm_statistics64_data_t vm{};
        mach_msg_type_number_t count=HOST_VM_INFO64_COUNT;
        auto host=mach_host_self();
        auto result=host_statistics64(host,HOST_VM_INFO64,(host_info64_t)&vm,&count);
        mach_port_deallocate(mach_task_self(),host);
        int pressure=0;
        size_t len=sizeof(pressure);
        if(result!=KERN_SUCCESS || count<HOST_VM_INFO64_COUNT ||
           sysctlbyname("kern.memorystatus_vm_pressure_level",&pressure,&len,nullptr,0)){
            level=0;headroom=0;purgeable=0;swapped=false;quiet=0;
            return slots=0;
        }
        purgeable=uint64_t(vm.purgeable_count)*vm_page_size;
        const uint64_t avail=(uint64_t(vm.free_count)+vm.external_page_count)*vm_page_size;
        // Credit back only our own currently allocated volatile Metal cache so
        // volatile pages never make the engine think macOS ran out of memory.
        const uint64_t effective=avail+std::min(ownVolatileBytes,purgeable);
        return choose(first,end,pressure,effective,vm.swapouts);
    }
};

// CPU-only storage for clean copies. Never map it into Metal. A layer is
// nonvolatile only while the CPU is accessing it. The kernel can discard it
// between visits, in which case the caller must invalidate every cached ID.
struct Reclaimable {
    mach_vm_address_t address=0;
    size_t bytes=0;
    Reclaimable()=default;
    Reclaimable(const Reclaimable &)=delete;
    ~Reclaimable(){ clear(); }
    void clear(){
        if(address) mach_vm_deallocate(mach_task_self(),address,bytes);
        address=0;
        bytes=0;
    }
    enum State {Unavailable, Empty, Retained};
    State acquire(size_t size){
        if(address && size!=bytes) clear();
        if(!address){
            mach_vm_address_t base=0;
            if(mach_vm_allocate(mach_task_self(),&base,size,VM_FLAGS_ANYWHERE|VM_FLAGS_PURGABLE)!=KERN_SUCCESS)
                return Unavailable;
            address=base;
            bytes=size;
            return Empty;
        }
        int mode=VM_PURGABLE_NONVOLATILE;
        if(mach_vm_purgable_control(mach_task_self(),address,VM_PURGABLE_SET_STATE,&mode)!=KERN_SUCCESS){
            clear();
            return Unavailable;
        }
        return (mode&VM_PURGABLE_STATE_MASK)==VM_PURGABLE_VOLATILE ? Retained : Empty;
    }
    void release(){
        int mode=VM_PURGABLE_VOLATILE;
        if(mach_vm_purgable_control(mach_task_self(),address,VM_PURGABLE_SET_STATE,&mode)!=KERN_SUCCESS)
            clear();
    }
};

// Q4 uses decimal GB for the entire model buffer budget. The cache is best effort.
// The OS can purge its pages even between two consecutive target passes.
struct SpareBudget {
    static constexpr unsigned maxSlots=80, iqSlots=24;
    static constexpr uint64_t MiB=1ULL<<20;
    static constexpr uint64_t target=5000000000ULL, ceiling=8000000000ULL;
    unsigned slots=0, stable=0, cooldown=0;
    bool waitForNormal=false;

    void observe(unsigned revisited,unsigned lost){
        // A purge can reclaim an entire generation's worth of copies
        // before the next pass. Stop copying until the machine recovers.
        if(revisited>=20 && lost*2>=revisited){
            waitForNormal=true;
            stable=0;
            cooldown=16;
        }
    }

    static unsigned fit(uint64_t limit,uint64_t fixed,uint64_t step){
        return fixed>=limit?0:unsigned(std::min<uint64_t>(maxSlots,(limit-fixed)/step));
    }
    unsigned choose(const HotBudget &vm,uint64_t fixed,uint64_t step){
        const auto free=vm.headroom;
        const bool normal=vm.level==1;
        if(waitForNormal){
            if(!normal || free<3584*MiB || vm.swapped || vm.debt) cooldown=16;
            else if(cooldown) --cooldown;
            if(!cooldown) waitForNormal=false;
            return slots=0;
        }
        // React immediately to current pressure and new swap traffic.
        // Existing swap files alone say little about the next allocation.
        if(!normal || free<2560*MiB || vm.debt>=8*MiB || vm.swapped){
            stable=0;
            cooldown=vm.level==2 && !vm.debt && !vm.swapped ? 3 : 8;
            return slots=0;
        }
        const auto cap=fit(ceiling,fixed,step);
        const auto goal=std::min(cap,fit(target,fixed,step));
        slots=std::min(slots,cap);
        if(free<4096*MiB) stable=0;
        if(free<3584*MiB) slots=std::min(slots,goal);
        if(cooldown){--cooldown;return slots;}
        // Growth above the target needs sustained normal pressure, a
        // separate safety margin, and time for recently added slots to fill.
        if(free>=4096*MiB && slots>=goal) ++stable;
        const bool expand=stable>=8;
        const uint64_t reserve=(expand?4096:2816)*MiB;
        const auto room=free>reserve?(free-reserve)/step:0;
        const auto desired=expand?cap:goal;
        if(slots<desired && room){
            const auto add=std::min<uint64_t>(room,8);
            slots=std::min(desired,slots+unsigned(add));
            stable=expand?4:0;
        }
        return slots;
    }

    // IQ2 and IQ3 set the budget once, then only shrink it under pressure.
    uint64_t initialSwapouts=0;
    static unsigned choose(bool first,unsigned previous,uint64_t available,size_t perSlot){
        constexpr uint64_t reserve=3584*MiB, floor=3072*MiB;
        if(first) return available>reserve ? std::min<uint64_t>(iqSlots,(available-reserve)/perSlot) : 0;
        if(available<floor) return 0;
        if(available<reserve-256*MiB) return previous/2;
        return previous;
    }
    void update(bool first,size_t perSlot){
        if(!first && !slots) return;
        vm_statistics64_data_t vm{};
        mach_msg_type_number_t count=HOST_VM_INFO64_COUNT;
        auto host=mach_host_self();
        auto result=host_statistics64(host,HOST_VM_INFO64,(host_info64_t)&vm,&count);
        mach_port_deallocate(mach_task_self(),host);
        if(result!=KERN_SUCCESS || count<HOST_VM_INFO64_COUNT){
            slots=0;
            return;
        }
        if(first) initialSwapouts=vm.swapouts;
        uint64_t available=(uint64_t(vm.free_count)+vm.external_page_count)*vm_page_size;
        slots=vm.swapouts==initialSwapouts ? choose(first,slots,available,perSlot) : 0;
    }
};
}
